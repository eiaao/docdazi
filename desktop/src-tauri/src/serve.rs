//! `docdazi serve DATA [off]`: what the macOS app asks for. The app starts it, writes one request a line and reads
//! one answer a line; the commands and their fields are those of the Windows app (commands.rs). `off`: changes are
//! not followed. It ends when its input does, so never later than the app.
//!
//! `{"id":1,"command":"seen_size"}` → `{"id":1,"result":0}` or `{"id":1,"error":{"code":"io","message":"…"}}`
//!
//! What notes something is done in the order it was asked for. The rest may take long and runs beside that.

use crate::error::{AppError, AppResult};
use crate::folder::Names;
use crate::pathkey;
use crate::seen::{Based, Looked, Seen};
use crate::services::lock_data_dir;
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::{self, BufRead, Write};
use std::path::{Path, PathBuf};
use std::sync::mpsc::channel;
use std::sync::Arc;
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
    MarkSeen { folder: String, files: Vec<Looked> },
    UndoSeen { folder: String },
    SeenSize,
    ClearSeen,
    /// The setting. Switched on again it starts over.
    TrackChanges { on: bool },
    /// What names a file with these bytes, in base64.
    Hash { bytes: String },
    /// The app has written a file. `based`: the hash its document was read or saved with last; none when all of it was made in the app.
    Saved { path: String, based: Option<String>, bytes: String },
    /// The app has put a file there that no document holds: a picture, a copy, a page that was exported.
    Made { path: String },
}

impl Command {
    fn notes(&self) -> bool {
        matches!(self, Command::MarkSeen { .. } | Command::UndoSeen { .. } | Command::ClearSeen | Command::TrackChanges { .. } | Command::Saved { .. } | Command::Made { .. })
    }

    fn run(self, seen: &Seen) -> AppResult<Value> {
        fn of(found: impl Serialize) -> AppResult<Value> {
            serde_json::to_value(found).map_err(|e| AppError::new("io", e.to_string()))
        }
        let read = |bytes: String| STANDARD.decode(bytes).map_err(|e| AppError::invalid(e.to_string()));
        match self {
            Command::UnseenFiles { folder, names } => of(seen.unlooked(&folder, &names)?),
            Command::CompareSeen { folder, path, hash, text } => of(seen.compare(&folder, &path, &hash, text.as_deref())?),
            Command::MarkSeen { folder, files } => of(seen.see(&folder, files)?),
            Command::UndoSeen { folder } => of(seen.unsee(&folder)?),
            Command::SeenSize => of(seen.size()?),
            Command::ClearSeen => of(seen.clear()?),
            Command::TrackChanges { on } => of(seen.switch(on)?),
            Command::Hash { bytes } => of(crate::disk::hash(&read(bytes)?)),
            Command::Made { path } => of(seen.saving(&pathkey::normalize(&path)?, Based::Own, || Ok(()))?),
            Command::Saved { path, based, bytes } => of(seen.saved(&pathkey::normalize(&path)?, based.as_deref().map_or(Based::Own, Based::On), &read(bytes)?)),
        }
    }
}

fn answer(id: u64, result: AppResult<Value>) {
    let line = match result {
        Ok(result) => json!({ "id": id, "result": result }),
        Err(error) => json!({ "id": id, "error": error }),
    };
    // The app is gone when nobody reads: the end of the input says so too.
    let _ = writeln!(io::stdout().lock(), "{line}");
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
    let seen = Arc::new(Seen::open(data, on));
    println!("{}", json!({ "ready": env!("CARGO_PKG_VERSION") }));
    let (notes, waiting) = channel::<Request>();
    let noting = {
        let seen = seen.clone();
        thread::spawn(move || waiting.into_iter().for_each(|request| answer(request.id, request.command.run(&seen))))
    };
    for line in io::stdin().lock().lines() {
        let request: Request = serde_json::from_str(&line?).map_err(|e| AppError::invalid(e.to_string()))?;
        if request.command.notes() {
            notes.send(request).expect("the other end lives as long");
        } else {
            let seen = seen.clone();
            thread::spawn(move || answer(request.id, request.command.run(&seen)));
        }
    }
    // The app wrote what it asked to note: that is still done, and nothing else waited for.
    drop(notes);
    noting.join().expect("a panic ends the program");
    Ok(())
}

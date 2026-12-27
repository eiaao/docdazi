//! The app's end of what the command line and the waiting AIs write under `inbox` (inbox.rs): takes in
//! what comes, answers questions, and tells the windows (`notes-changed`) when something is news.

use crate::app::AppState;
use crate::cli::{self, folder_of};
use crate::inbox::{Event, Presence};
use notify::{RecursiveMode, Watcher as _};
use serde::Serialize;
use serde_json::{json, Value};
use std::sync::mpsc;
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager, UserAttentionType};

/// A session falls silent without a sign: while there is one that spoke, it is looked for this often.
const LOOK: Duration = Duration::from_secs(2);
/// What comes together is read together.
const SETTLE: Duration = Duration::from_millis(30);

#[derive(Clone, Serialize)]
struct OpenForAi {
    path: String,
    /// The user is in this window. The web view says so of windows behind others too.
    front: bool,
}

pub fn tell(app: &AppHandle) {
    if let Err(err) = app.emit("notes-changed", ()) {
        eprintln!("DocDazi: notes-changed: {err}");
    }
}

/// For as long as the app runs.
pub fn listen(app: &AppHandle) -> notify::Result<()> {
    let app = app.clone();
    let (sender, heard) = mpsc::channel();
    let mut watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
        if let Err(err) = event {
            eprintln!("DocDazi: inbox: {err}");
        }
        // Fails only when the thread below is gone, with the app.
        let _ = sender.send(());
    })?;
    let dir = app.state::<AppState>().services.inbox.dir().to_path_buf();
    watcher.watch(&dir.join("in"), RecursiveMode::NonRecursive)?;
    watcher.watch(&dir.join("sessions"), RecursiveMode::Recursive)?;
    std::thread::spawn(move || {
        // Moved in: it listens as long as it lives.
        let _watcher = watcher;
        let mut before = None;
        loop {
            let now = match hear(&app) {
                Ok(now) => Some(now),
                Err(err) => {
                    eprintln!("DocDazi: inbox: {err}");
                    None
                }
            };
            if now.is_some() && now != before {
                tell(&app);
                before = now.clone();
            }
            // After an error too: what was not read then is read next time.
            let watching = now.is_none_or(|(_, sessions)| sessions.iter().any(|(_, presence, _)| *presence != Presence::Away));
            if watching {
                let _ = heard.recv_timeout(LOOK);
            } else if heard.recv().is_err() {
                return;
            }
            std::thread::sleep(SETTLE);
            while heard.try_recv().is_ok() {}
        }
    });
    Ok(())
}

/// The state of the book and of each session, to see whether something is news.
type News = (u64, Vec<(String, Presence, u64)>);

fn hear(app: &AppHandle) -> crate::error::AppResult<News> {
    let services = app.state::<AppState>().services.clone();
    let inbox = &services.inbox;
    for (name, event) in inbox.receive()? {
        let (app, services) = (app.clone(), services.clone());
        // A look at a large folder does not hold up the rest.
        std::thread::spawn(move || {
            let answer = match event {
                Event::Open { path } => json!({ "opened": open(&app, &path) }),
                Event::Changes { folder } => {
                    let folders = cli::folders(&app.state::<AppState>().coordinator().layouts());
                    serde_json::to_value(cli::changes(&services.seen, &services.inbox.desk(), &folders, &folder)).expect("a report serializes")
                }
                Event::Got { .. } | Event::Reply { .. } => Value::Null,
            };
            if let Err(err) = services.inbox.answer(&name, &answer) {
                eprintln!("DocDazi: {name}: {err}");
            }
        });
    }
    let sessions = inbox.listen()?.into_iter().map(|(session, presence)| (session.key, presence, session.at)).collect();
    Ok((inbox.rev(), sessions))
}

/// Shows a file in the window that has its folder, without coming to the front: the user may be typing
/// elsewhere. Its button in the taskbar says that there is something.
fn open(app: &AppHandle, path: &str) -> bool {
    let state = app.state::<AppState>();
    let label = {
        let coordinator = state.coordinator();
        let folders = cli::folders(&coordinator.layouts());
        folder_of(&folders, path).and_then(|folder| coordinator.folder_window(folder))
    };
    let Some(window) = label.and_then(|label| app.get_webview_window(&label)) else { return false };
    let front = window.is_focused().unwrap_or(false);
    if let Err(err) = window.emit_to(window.label(), "open-for-ai", OpenForAi { path: path.to_string(), front }) {
        eprintln!("DocDazi: open-for-ai: {err}");
        return false;
    }
    if !front {
        flash(&window);
    }
    true
}

pub fn flash(window: &tauri::WebviewWindow) {
    if let Err(err) = window.request_user_attention(Some(UserAttentionType::Informational)) {
        eprintln!("DocDazi: {}: {err}", window.label());
    }
}

//! The app's end of what the command line and the waiting AIs write under `inbox` (inbox.rs): takes in
//! what comes, answers questions, and tells the windows (`notes-changed`) when something is news.

use crate::app::AppState;
use crate::cli::{self, folder_of};
use crate::ear::{self, News};
use crate::error::AppResult;
use crate::inbox::Event;
use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager, UserAttentionType};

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
    let dir = app.state::<AppState>().services.inbox.dir().to_path_buf();
    let (hears, tells) = (app.clone(), app.clone());
    ear::listen(&dir, move || hear(&hears), move || tell(&tells))
}

fn hear(app: &AppHandle) -> AppResult<News> {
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
    ear::news(inbox)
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

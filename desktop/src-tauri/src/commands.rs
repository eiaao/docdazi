//! The commands of contract.md, each a thin wrapper over the services. Argument types are the
//! validation: they are checked once here, as Tauri deserializes them.

use crate::app::{self, Adoption, AppState};
use crate::compare::Change;
use crate::disk::{self, Baseline, Expected, Format, Known, LineEnding, ReadResult};
use crate::encoding::Encoding;
use crate::error::{AppError, AppResult};
use crate::filter::{Counts, FileFilter, Filtered, Found as FoundFiles};
use crate::folder::{self, Filter, Names, Node};
use crate::git;
use crate::git_log::{self, Id, Turn, Turns};
use crate::inbox::{Inbox, Lang, Note, Overview};
use crate::lifecycle::{QuitReason, Reply};
use crate::notes::{self, Hit};
use crate::pathkey;
use crate::picture;
use crate::place::{Found, Place};
use crate::print;
use crate::recovery::{self, RecoveryEntry, RecoveryRecord};
use crate::registry::ClaimResult;
use crate::seen::{self, Asked, Based, Compared, Looked, Restored, Undone, Unlooked};
use crate::services::{SaveAsResult, Services, Versions};
use crate::session::Snapshot;
use crate::store::{Prefs, Recent};
use crate::talk;
use crate::trash;
use crate::terminal::{self, Said, Shell, Terminal};
use crate::update;
use crate::web::{self, Page};
use crate::wsl::Wsl;
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use tauri::{AppHandle, Emitter, Manager, State};

/// Disk work runs off the main thread and off the async workers.
async fn blocking<T: Send + 'static>(services: &Arc<Services>, job: impl FnOnce(&Services) -> AppResult<T> + Send + 'static) -> AppResult<T> {
    let services = services.clone();
    tauri::async_runtime::spawn_blocking(move || job(&services)).await.map_err(|e| AppError::new("io", e.to_string()))?
}

fn broadcast<T: Serialize + Clone>(app: &AppHandle, event: &str, payload: &T) {
    if let Err(err) = app.emit(event, payload) {
        eprintln!("DocDazi: {event}: {err}");
    }
}

// 1. Ownership

#[tauri::command]
pub async fn claim_open(state: State<'_, AppState>, path: String, window_label: String, tab_id: String, request_id: String) -> AppResult<ClaimResult> {
    blocking(&state.services, move |s| s.claim_open(&path, &window_label, &tab_id, &request_id)).await
}

#[tauri::command]
pub fn commit_open(state: State<'_, AppState>, key: String, request_id: String) -> AppResult<()> {
    state.services.registry.commit_open(&key, &request_id)
}

#[tauri::command]
pub fn cancel_open(state: State<'_, AppState>, key: String, request_id: String) {
    state.services.registry.cancel_open(&key, &request_id)
}

#[tauri::command]
pub fn release(state: State<'_, AppState>, key: String, window_label: String, tab_id: String) {
    state.services.registry.release(&key, &window_label, &tab_id)
}

#[tauri::command]
pub fn transfer_owner(state: State<'_, AppState>, key: String, from_label: String, to_label: String, tab_id: String) -> AppResult<()> {
    state.services.registry.transfer(&key, &from_label, &to_label, &tab_id)
}

// 2. Reading and writing

fn allow_asset(app: &AppHandle, path: &Path) -> AppResult<()> {
    app.asset_protocol_scope().allow_file(path).map_err(|e| AppError::new("io", e.to_string()))
}

/// A file that is looked at comes without text; the asset protocol serves it from then on.
#[tauri::command]
pub async fn read_document(app: AppHandle, state: State<'_, AppState>, path: String, known: Option<Known>) -> AppResult<ReadResult> {
    let file = pathkey::normalize(&path)?;
    let read = blocking(&state.services, move |s| s.read_document(&path, known.as_ref())).await?;
    if disk::is_viewed(&file) {
        allow_asset(&app, &file)?;
    }
    Ok(read)
}

/// The whole text of a file, to copy it without opening it.
#[tauri::command]
pub async fn read_text(state: State<'_, AppState>, path: String) -> AppResult<String> {
    blocking(&state.services, move |s| s.read_text(&path)).await
}

/// A picture the web view has no decoder for, as PNG.
#[tauri::command]
pub async fn picture_png(state: State<'_, AppState>, path: String) -> AppResult<tauri::ipc::Response> {
    let png = blocking(&state.services, move |_| picture::as_png(&pathkey::normalize(&path)?)).await?;
    Ok(tauri::ipc::Response::new(png))
}

#[derive(Serialize)]
pub struct Written {
    baseline: Baseline,
}

/// `based`: the hash the document was read or saved with last; a file made here has none.
#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn write_document(
    state: State<'_, AppState>,
    path: String,
    text: String,
    line_ending: LineEnding,
    encoding: Encoding,
    expected: Expected,
    based: Option<String>,
) -> AppResult<Written> {
    blocking(&state.services, move |s| s.write_based(&path, &text, Format { line_ending, encoding }, &expected, based.as_deref()).map(|baseline| Written { baseline })).await
}

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn save_as(
    state: State<'_, AppState>,
    from_key: Option<String>,
    path: String,
    window_label: String,
    tab_id: String,
    text: String,
    line_ending: LineEnding,
    encoding: Encoding,
    expected: Expected,
) -> AppResult<SaveAsResult> {
    blocking(&state.services, move |s| s.save_as(from_key.as_deref(), &path, &window_label, &tab_id, &text, Format { line_ending, encoding }, &expected)).await
}

#[tauri::command]
pub async fn stat_document(state: State<'_, AppState>, path: String) -> AppResult<Option<Baseline>> {
    blocking(&state.services, move |s| s.stat_document(&path)).await
}

#[tauri::command]
pub fn watch(state: State<'_, AppState>, path: String, window_label: String) -> AppResult<()> {
    state.watcher.watch(&path, &window_label)
}

#[tauri::command]
pub fn unwatch(state: State<'_, AppState>, path: String, window_label: String) -> AppResult<()> {
    state.watcher.unwatch(&path, &window_label)
}

/// `folder-changed` goes to the window from now on, for this folder instead of the one before (folder_watch.rs).
#[tauri::command]
pub async fn watch_folder(app: AppHandle, state: State<'_, AppState>, path: String, generated: Vec<String>, window_label: String) -> AppResult<()> {
    blocking(&state.services, move |_| {
        let (emitter, label) = (app.clone(), window_label.clone());
        app.state::<AppState>().folder_watches.watch(&window_label, &path, generated, move |change| {
            if let Err(err) = emitter.emit_to(label.as_str(), "folder-changed", change) {
                eprintln!("DocDazi: folder-changed to {label}: {err}");
            }
        })
    })
    .await
}

#[tauri::command]
pub fn unwatch_folder(state: State<'_, AppState>, window_label: String) {
    state.folder_watches.unwatch(&window_label);
}

// 3. Recovery

#[tauri::command]
pub async fn write_recovery(state: State<'_, AppState>, record: RecoveryRecord) -> AppResult<()> {
    blocking(&state.services, move |s| s.recovery.write(&record)).await
}

#[tauri::command]
pub async fn delete_recovery(state: State<'_, AppState>, doc_id: String, version: u64) -> AppResult<()> {
    blocking(&state.services, move |s| s.recovery.delete(&doc_id, version)).await
}

#[derive(Serialize)]
pub struct Preserved {
    path: String,
}

#[tauri::command]
pub async fn preserve_draft(app: AppHandle, state: State<'_, AppState>, doc_id: String, suggested_name: String, text: String) -> AppResult<Preserved> {
    recovery::check_doc_id(&doc_id)?;
    let now = chrono::Local::now().naive_local();
    let (path, recent) = blocking(&state.services, move |s| s.preserve_draft(&doc_id, &suggested_name, &text, now)).await?;
    broadcast(&app, "recent-changed", &recent);
    Ok(Preserved { path })
}

/// The records classified at startup (each window also gets its share in `get_window_init`).
#[tauri::command]
pub fn take_recovery(state: State<'_, AppState>) -> Vec<RecoveryEntry> {
    state.recovery.clone()
}

// 4. Session and preferences

#[tauri::command]
pub fn report_layout(app: AppHandle, state: State<'_, AppState>, window_label: String, seq: u64, snapshot: Snapshot) {
    let effects = state.coordinator().report_layout(&window_label, seq, snapshot);
    app::run_effects(&app, effects);
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowInit {
    snapshot: Option<Snapshot>,
    recovery: Vec<RecoveryEntry>,
    pending_opens: Vec<String>,
    prefs: Prefs,
    adopt: Option<Adoption>,
}

#[tauri::command]
pub fn get_window_init(state: State<'_, AppState>, window_label: String) -> WindowInit {
    let (snapshot, recovery, adopt) = {
        let mut init = state.init.lock().expect("init");
        (init.snapshots.remove(&window_label), init.recovery.remove(&window_label).unwrap_or_default(), init.adopt.remove(&window_label))
    };
    let pending_opens = state.coordinator().window_initialized(&window_label);
    WindowInit { snapshot, recovery, pending_opens, prefs: state.services.store.prefs(), adopt }
}

#[tauri::command]
pub fn get_prefs(state: State<'_, AppState>) -> Prefs {
    state.services.store.prefs()
}

#[tauri::command]
pub fn update_prefs(app: AppHandle, state: State<'_, AppState>, patch: Map<String, Value>) -> AppResult<Prefs> {
    let prefs = state.services.update_prefs(patch)?;
    broadcast(&app, "prefs-changed", &prefs);
    Ok(prefs)
}

#[tauri::command]
pub fn add_recent_file(app: AppHandle, state: State<'_, AppState>, path: String) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.add_recent(&path))
}

#[tauri::command]
pub fn get_recent_files(state: State<'_, AppState>) -> Recent {
    state.services.store.recent()
}

#[tauri::command]
pub fn remember_position(state: State<'_, AppState>, path: String, offset: f64) -> AppResult<()> {
    state.services.store.remember_position(&path, offset).map_err(|e| AppError::io_at(e, "positions.json"))
}

#[tauri::command]
pub fn get_position(state: State<'_, AppState>, path: String) -> Option<f64> {
    state.services.store.position(&path)
}

// 5. Close and quit

#[tauri::command]
pub async fn lifecycle_reply(app: AppHandle, state: State<'_, AppState>, id: u64, reply: Reply) -> AppResult<()> {
    let effects = state.coordinator().reply(id, reply)?;
    app::run_effects(&app, effects);
    Ok(())
}

#[tauri::command]
pub async fn request_quit(app: AppHandle, state: State<'_, AppState>, reason: Option<QuitReason>) -> AppResult<()> {
    let effects = state.coordinator().request_quit(reason.unwrap_or(QuitReason::Normal));
    app::run_effects(&app, effects);
    Ok(())
}

// 7. Other

#[tauri::command]
pub fn open_external(url: String) -> AppResult<()> {
    let scheme = url.split_once(':').map(|(s, _)| s.to_ascii_lowercase()).unwrap_or_default();
    if !["http", "https", "mailto"].contains(&scheme.as_str()) {
        return Err(AppError::invalid(format!("only http, https and mailto links open externally: {url}")));
    }
    tauri_plugin_opener::open_url(&url, None::<&str>).map_err(|e| AppError::new("io", e.to_string()))
}

#[tauri::command]
pub fn reveal_in_folder(path: String) -> AppResult<()> {
    let path = pathkey::normalize(&path)?;
    tauri_plugin_opener::reveal_item_in_dir(&path).map_err(|e| AppError::new("io", e.to_string()))
}

#[tauri::command]
pub fn open_with_system(path: String) -> AppResult<()> {
    let path = pathkey::normalize(&path)?;
    if !path.is_file() {
        return Err(AppError::new("not-found", path.display().to_string()));
    }
    let opened = if folder::opens_in_system(&path) {
        tauri_plugin_opener::open_path(&path, None::<&str>)
    } else {
        tauri_plugin_opener::reveal_item_in_dir(&path)
    };
    opened.map_err(|e| AppError::new("io", e.to_string()))
}

fn window(app: &AppHandle, label: &str) -> AppResult<tauri::WebviewWindow> {
    app.get_webview_window(label).ok_or_else(|| AppError::new("not-found", format!("no window {label}")))
}

#[tauri::command]
pub fn set_title(app: AppHandle, window_label: String, title: String) -> AppResult<()> {
    window(&app, &window_label)?.set_title(&title).map_err(|e| AppError::new("io", e.to_string()))
}

fn send<T: Serialize + Clone>(app: &AppHandle, label: &str, event: &str, payload: T) -> AppResult<()> {
    app.emit_to(label, event, payload).map_err(|e| AppError::new("io", format!("{event} to {label}: {e}")))
}

/// Brings a window to the front, showing the tab if one is named, at `line` if there is one.
#[tauri::command]
pub fn focus_window(app: AppHandle, window_label: String, tab_id: Option<String>, line: Option<usize>) -> AppResult<()> {
    window(&app, &window_label)?;
    if let Some(tab_id) = tab_id {
        send(&app, &window_label, "show-tab", serde_json::json!({ "tabId": tab_id, "line": line }))?;
    }
    app::focus(&app, &window_label);
    Ok(())
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OtherWindow {
    window_label: String,
    snapshot: Snapshot,
}

/// The tabs of the other windows, for the list of all tabs.
#[tauri::command]
pub fn other_windows(state: State<'_, AppState>, window_label: String) -> Vec<OtherWindow> {
    state.coordinator().other_windows(&window_label).into_iter().map(|(window_label, snapshot)| OtherWindow { window_label, snapshot }).collect()
}

/// Asks another window to close one of its tabs, the way its own close button does.
#[tauri::command]
pub fn close_tab_in(app: AppHandle, window_label: String, tab_id: String) -> AppResult<()> {
    window(&app, &window_label)?;
    send(&app, &window_label, "close-tab", serde_json::json!({ "tabId": tab_id }))
}

/// A window that starts as `snapshot` says, next to `beside`, with a tab for it when one is moving there.
fn new_window(app: &AppHandle, state: &AppState, label: &str, beside: &str, snapshot: Snapshot, adopt: Option<Adoption>) -> AppResult<()> {
    if !state.coordinator().accepts_windows() {
        return Err(AppError::new("busy", "DocDazi is quitting"));
    }
    {
        let mut init = state.init.lock().expect("init");
        init.snapshots.insert(label.to_string(), snapshot);
        init.adopt.extend(adopt.map(|adopt| (label.to_string(), adopt)));
    }
    app::create_window(app, label, Some(beside), false).map_err(|e| AppError::new("io", e.to_string()))
}

#[tauri::command]
pub async fn open_window(app: AppHandle, state: State<'_, AppState>, from: tauri::WebviewWindow, snapshot: Snapshot) -> AppResult<()> {
    new_window(&app, &state, &app::new_label(), from.label(), snapshot, None)
}

/// What the close button of the title bar does.
#[tauri::command]
pub async fn close_window(app: AppHandle, state: State<'_, AppState>, window_label: String) -> AppResult<()> {
    let effects = state.coordinator().close_requested(&window_label);
    app::run_effects(&app, effects);
    Ok(())
}

#[tauri::command]
pub fn set_floating(app: AppHandle, window_label: String, floating: bool) -> AppResult<()> {
    window(&app, &window_label)?.set_always_on_top(floating).map_err(|e| AppError::new("io", e.to_string()))
}

/// Hands a tab to another window, or to a new one that starts as `snapshot`, and waits until that window has it in place.
#[tauri::command]
pub async fn move_tab(
    app: AppHandle,
    state: State<'_, AppState>,
    from: tauri::WebviewWindow,
    to_label: Option<String>,
    snapshot: Snapshot,
    payload: Value,
) -> AppResult<()> {
    let label = to_label.clone().unwrap_or_else(app::new_label);
    let (id, mut answer) = state.moves.begin(&label);
    let adoption = Adoption { id, payload };
    match to_label {
        Some(_) => send(&app, &label, "adopt-tab", adoption)?,
        None => new_window(&app, &state, &label, from.label(), snapshot, Some(adoption))?,
    }
    match answer.recv().await {
        Some(Ok(())) => app::focus(&app, &label),
        Some(Err(message)) => return Err(AppError::new("io", message)),
        None => return Err(AppError::new("not-found", "the other window closed")),
    }
    Ok(())
}

#[tauri::command]
pub fn adopt_reply(state: State<'_, AppState>, id: String, error: Option<String>) {
    state.moves.finish(&id, error.map_or(Ok(()), Err));
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UnderPointer {
    window_label: String,
    x: f64,
    y: f64,
}

/// The other document window a tab is being dragged over, which is told so it can show the place.
#[tauri::command]
pub fn window_under_pointer(app: AppHandle, window_label: String) -> AppResult<Option<UnderPointer>> {
    let place = || -> tauri::Result<Option<UnderPointer>> {
        let at = app.cursor_position()?;
        let Some(window) = app::window_at(&app, at).filter(|w| w.label() != window_label) else { return Ok(None) };
        let (origin, scale) = (window.inner_position()?, window.scale_factor()?);
        let (x, y) = ((at.x - f64::from(origin.x)) / scale, (at.y - f64::from(origin.y)) / scale);
        Ok(Some(UnderPointer { window_label: window.label().to_string(), x, y }))
    };
    let under = place().map_err(|e| AppError::new("io", e.to_string()))?;
    if let Some(under) = &under {
        send(&app, &under.window_label, "tab-over", serde_json::json!({ "x": under.x, "y": under.y }))?;
    }
    Ok(under)
}

#[tauri::command]
pub fn app_version(app: AppHandle) -> String {
    app.package_info().version.to_string()
}

const IMAGE_EXTENSIONS: [&str; 9] = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "ico", "avif"];

/// A local image reference of a document as an absolute path: `file://` URLs, percent escapes,
/// queries and fragments handled, relative paths taken from the document's folder.
pub fn asset_path(doc_path: &str, src: &str) -> AppResult<PathBuf> {
    let src = src.strip_prefix("file://").unwrap_or(src);
    if src.contains("://") || src.starts_with("data:") {
        return Err(AppError::invalid(format!("not a local file: {src}")));
    }
    let src = src.split(['?', '#']).next().unwrap_or_default();
    let decoded = percent_encoding::percent_decode_str(src).decode_utf8_lossy().into_owned();
    // `file:///C:/x.png` leaves `/C:/x.png`.
    let decoded = if cfg!(windows) && decoded.as_bytes().get(2) == Some(&b':') { decoded[1..].to_string() } else { decoded };
    let joined = if Path::new(&decoded).is_absolute() {
        PathBuf::from(decoded)
    } else {
        let doc = pathkey::normalize(doc_path)?;
        doc.parent().ok_or_else(|| AppError::invalid(format!("not a file path: {doc_path}")))?.join(decoded)
    };
    let path = pathkey::normalize(&joined.to_string_lossy())?;
    let extension = path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    if !IMAGE_EXTENSIONS.contains(&extension.as_str()) {
        return Err(AppError::new("not-an-image", path.display().to_string()));
    }
    Ok(path)
}

/// Resolves the image and lets the asset protocol serve exactly that file.
#[tauri::command]
pub fn resolve_asset(app: AppHandle, doc_path: String, src: String) -> AppResult<String> {
    let path = asset_path(&doc_path, &src)?;
    if !path.is_file() {
        return Err(AppError::new("not-found", path.display().to_string()));
    }
    allow_asset(&app, &path)?;
    Ok(path.to_string_lossy().into_owned())
}

// Working folder

/// The folder's files as a tree (folder.rs). The front end names the files it knows and the generated folders.
#[tauri::command]
pub async fn scan_folder(state: State<'_, AppState>, path: String, filter: Filter, names: Names) -> AppResult<Vec<Node>> {
    blocking(&state.services, move |_| folder::scan(Path::new(&path), filter, &names)).await
}

/// The files the window would show without a filter, in the tree's order, for the three commands below
/// (filter.rs). Once this has answered, they can be asked about it.
#[tauri::command]
pub async fn list_files(state: State<'_, AppState>, list: String, version: u64, files: Vec<String>) -> AppResult<()> {
    let lists = state.lists.clone();
    blocking(&state.services, move |_| Ok(lists.set(list, version, files))).await
}

#[tauri::command]
pub async fn filter_files(state: State<'_, AppState>, list: String, version: u64, filter: FileFilter) -> AppResult<Filtered> {
    let list = state.lists.get(&list, version)?;
    blocking(&state.services, move |_| Ok(list.filter(&filter))).await
}

#[tauri::command]
pub async fn find_files(state: State<'_, AppState>, list: String, version: u64, filter: FileFilter, query: String, regex: bool) -> AppResult<FoundFiles> {
    let list = state.lists.get(&list, version)?;
    blocking(&state.services, move |_| Ok(list.find(&filter, &query, regex))).await
}

#[tauri::command]
pub async fn count_files(state: State<'_, AppState>, list: String, version: u64, filters: Vec<FileFilter>) -> AppResult<Counts> {
    let list = state.lists.get(&list, version)?;
    blocking(&state.services, move |_| Ok(list.count(&filters))).await
}

#[tauri::command]
pub async fn git_status(state: State<'_, AppState>, path: String) -> AppResult<Option<git::Status>> {
    blocking(&state.services, move |_| git::status(Path::new(&path))).await
}

// Git history (git_log.rs). `folder` is the working folder; a later request with the same `turn.of` ends an earlier one.

async fn asking_git<T: Send + 'static>(state: &State<'_, AppState>, folder: String, job: impl FnOnce(&Turns, &Path) -> AppResult<T> + Send + 'static) -> AppResult<T> {
    let turns = state.git_turns.clone();
    blocking(&state.services, move |_| job(&turns, &pathkey::normalize(&folder)?)).await
}

/// `null` outside a repository.
#[tauri::command]
pub async fn git_repository(state: State<'_, AppState>, turn: Turn, folder: String) -> AppResult<Option<git_log::Repository>> {
    asking_git(&state, folder, move |turns, folder| git_log::repository(turns, &turn, folder)).await
}

/// `from`: a commit, or HEAD when there is none. With `path` the history of that file.
#[tauri::command]
pub async fn git_line(state: State<'_, AppState>, turn: Turn, folder: String, from: Option<Id>, path: Option<String>, count: usize) -> AppResult<git_log::Line> {
    asking_git(&state, folder, move |turns, folder| git_log::line(turns, &turn, folder, from.as_ref(), path.as_deref(), count)).await
}

/// By the ids of the merges from `from` until before `until`, along the first parents.
#[tauri::command]
pub async fn git_merges(state: State<'_, AppState>, turn: Turn, folder: String, from: Id, until: Option<Id>) -> AppResult<HashMap<Id, usize>> {
    asking_git(&state, folder, move |turns, folder| git_log::merges(turns, &turn, folder, &from, until.as_ref())).await
}

#[tauri::command]
pub async fn git_merged(state: State<'_, AppState>, turn: Turn, folder: String, commit: Id, skip: usize, count: usize) -> AppResult<git_log::Part> {
    asking_git(&state, folder, move |turns, folder| git_log::merged(turns, &turn, folder, &commit, skip, count)).await
}

#[tauri::command]
pub async fn git_search(state: State<'_, AppState>, turn: Turn, folder: String, from: Id, query: String, skip: usize, count: usize) -> AppResult<git_log::Part> {
    asking_git(&state, folder, move |turns, folder| git_log::search(turns, &turn, folder, &from, &query, skip, count)).await
}

/// Without `commit`: of the one that is checked out. `show`: with both versions of the file `path`, or of the first.
#[tauri::command]
pub async fn git_commit(state: State<'_, AppState>, turn: Turn, folder: String, commit: Option<Id>, show: bool, path: Option<String>) -> AppResult<git_log::Changed> {
    asking_git(&state, folder, move |turns, folder| git_log::commit(turns, &turn, folder, commit.as_ref(), show, path.as_deref())).await
}

/// Without `to`: against the files as they are now.
#[tauri::command]
pub async fn git_compare(state: State<'_, AppState>, turn: Turn, folder: String, from: Id, to: Option<Id>, own: bool) -> AppResult<git_log::Compared> {
    asking_git(&state, folder, move |turns, folder| git_log::compare(turns, &turn, folder, &from, to.as_ref(), own)).await
}

/// `disk`: the new side is the file as it is now.
#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn git_file(state: State<'_, AppState>, turn: Turn, folder: String, path: String, old: Option<Id>, new: Option<Id>, disk: bool) -> AppResult<git_log::Versions> {
    asking_git(&state, folder, move |turns, folder| git_log::file(turns, &turn, folder, &path, old.as_ref(), new.as_ref(), disk)).await
}

/// What a picture or a PDF held.
#[tauri::command]
pub async fn git_bytes(state: State<'_, AppState>, turn: Turn, folder: String, object: Id) -> AppResult<tauri::ipc::Response> {
    asking_git(&state, folder, move |turns, folder| git_log::bytes(turns, &turn, folder, &object)).await.map(tauri::ipc::Response::new)
}

/// Never over a file that is open in a tab. That another one may be replaced was asked before.
#[tauri::command]
pub async fn git_save_version(state: State<'_, AppState>, folder: String, object: Id, to: String, window_label: String) -> AppResult<()> {
    blocking(&state.services, move |s| {
        let file = pathkey::resolve(&to)?;
        let tab = object.to_string();
        s.registry.begin_save_as(&file, None, &window_label, &tab)?;
        let written = s.seen.saving(&file.path, Based::Own, None, || git_log::save(&pathkey::normalize(&folder)?, &object, &file.path));
        s.registry.abort_save_as(&file.key, &window_label, &tab);
        written
    })
    .await
}

/// Ends what runs for a tab that closes: every turn whose name begins with `of`.
#[tauri::command]
pub fn git_stop(state: State<'_, AppState>, of: String) {
    state.git_turns.stop(&of);
}

// What changed since the user saw it last (seen.rs)

/// The files of a working folder with something not looked at yet.
#[tauri::command]
pub async fn unseen_files(state: State<'_, AppState>, folder: String, names: Names) -> AppResult<Unlooked> {
    blocking(&state.services, move |s| {
        let found = s.seen.unlooked(&folder, &names)?;
        // For `docdazi changes` while the app is closed.
        s.inbox.know(|desk| desk.names = Some(names))?;
        Ok(found)
    })
    .await
}

/// `hash` is that of the baseline of the document; `text` is given only when it has edits.
#[tauri::command]
pub async fn compare_seen(state: State<'_, AppState>, folder: String, path: String, hash: String, text: Option<String>) -> AppResult<Compared> {
    blocking(&state.services, move |s| s.seen.compare(&folder, &path, &hash, text.as_deref())).await
}

/// Answers the step, for `undo_step`.
#[tauri::command]
pub async fn mark_seen(state: State<'_, AppState>, files: Vec<Looked>) -> AppResult<u64> {
    blocking(&state.services, move |s| s.seen.see(files)).await
}

/// Puts a place back, or one of its rows, in a file that is on screen as it is on disk.
#[tauri::command]
pub async fn restore_place(state: State<'_, AppState>, folder: String, path: String, hash: Option<String>, encoding: Option<Encoding>, place: Change) -> AppResult<Restored> {
    blocking(&state.services, move |s| s.restore_place(&Asked { folder, path, hash, encoding, state: None }, &place)).await
}

/// Puts a whole file back: its text, the file itself when it is gone, or its name. A new one goes to the recycle bin.
#[tauri::command]
pub async fn restore_file(app: AppHandle, state: State<'_, AppState>, folder: String, path: String, hash: Option<String>, encoding: Option<Encoding>, listed: seen::State) -> AppResult<Restored> {
    let restored = blocking(&state.services, move |s| s.restore_file(&Asked { folder, path, hash, encoding, state: Some(listed) }, trash::discard)).await?;
    broadcast(&app, "notes-changed", &());
    Ok(restored)
}

/// Takes a `mark_seen`, `restore_place` or `restore_file` back.
#[tauri::command]
pub async fn undo_step(app: AppHandle, state: State<'_, AppState>, step: u64) -> AppResult<Undone> {
    let undone = blocking(&state.services, move |s| s.undo_step(step)).await?;
    broadcast(&app, "notes-changed", &());
    Ok(undone)
}

/// In bytes.
#[tauri::command]
pub async fn seen_size(state: State<'_, AppState>) -> AppResult<u64> {
    blocking(&state.services, move |s| s.seen.size()).await
}

#[tauri::command]
pub async fn clear_seen(state: State<'_, AppState>) -> AppResult<()> {
    blocking(&state.services, move |s| s.seen.clear()).await
}

// Remarks (inbox.rs). Every window is told when one of them changes something.

/// `lang`: `zh` or `en`, how the command line and the AIs are written to.
#[tauri::command]
pub async fn notes_overview(state: State<'_, AppState>, lang: Lang) -> AppResult<Overview> {
    blocking(&state.services, move |s| {
        s.inbox.know(|desk| desk.lang = lang)?;
        s.inbox.overview()
    })
    .await
}

async fn changing<T: Send + 'static>(app: &AppHandle, state: &State<'_, AppState>, job: impl FnOnce(&Inbox) -> AppResult<T> + Send + 'static) -> AppResult<T> {
    let result = blocking(&state.services, move |s| job(&s.inbox)).await?;
    talk::tell(app);
    Ok(result)
}

/// `text` is the whole document as it is on the page, where `place` is in.
#[tauri::command]
pub async fn begin_note(app: AppHandle, state: State<'_, AppState>, path: String, text: String, place: Place) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.begin(&path, &text, place)).await
}

/// On every pause; the windows hear of it when the writing ends.
#[tauri::command]
pub async fn keep_note_draft(state: State<'_, AppState>, words: String) -> AppResult<()> {
    blocking(&state.services, move |s| s.inbox.keep_draft(Some(&words))).await
}

#[tauri::command]
pub async fn drop_note_draft(app: AppHandle, state: State<'_, AppState>) -> AppResult<()> {
    changing(&app, &state, |inbox| inbox.keep_draft(None)).await
}

#[tauri::command]
pub async fn add_note(app: AppHandle, state: State<'_, AppState>, words: String) -> AppResult<Note> {
    changing(&app, &state, move |inbox| inbox.add(&words)).await
}

#[tauri::command]
pub async fn edit_note(app: AppHandle, state: State<'_, AppState>, id: u32, words: String) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.edit(id, &words)).await
}

#[tauri::command]
pub async fn ask_again(app: AppHandle, state: State<'_, AppState>, id: u32, words: String) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.more(id, &words)).await
}

#[tauri::command]
pub async fn solve_note(app: AppHandle, state: State<'_, AppState>, id: u32, solved: bool) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.solve(id, solved)).await
}

/// Gives the note as it was, for `restore_note`.
#[tauri::command]
pub async fn remove_note(app: AppHandle, state: State<'_, AppState>, id: u32) -> AppResult<Note> {
    changing(&app, &state, move |inbox| inbox.remove(id)).await
}

#[tauri::command]
pub async fn restore_note(app: AppHandle, state: State<'_, AppState>, note: Note) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.restore(note)).await
}

#[tauri::command]
pub async fn choose_ai(app: AppHandle, state: State<'_, AppState>, folder: String, session: String) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.choose(&folder, &session)).await
}

#[tauri::command]
pub async fn locate_notes(state: State<'_, AppState>, path: String, text: String) -> AppResult<HashMap<u32, Found>> {
    blocking(&state.services, move |s| s.inbox.locate(&path, &text)).await
}

#[tauri::command]
pub async fn hand_over(app: AppHandle, state: State<'_, AppState>, ids: Vec<u32>, to: String, lang: Lang) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.hand_over(&ids, &to, lang)).await
}

#[tauri::command]
pub async fn notes_as_text(state: State<'_, AppState>, ids: Vec<u32>, lang: Lang) -> AppResult<String> {
    blocking(&state.services, move |s| s.inbox.clipboard(&ids, lang)).await
}

#[tauri::command]
pub async fn notes_copied(app: AppHandle, state: State<'_, AppState>, ids: Vec<u32>) -> AppResult<()> {
    changing(&app, &state, move |inbox| inbox.copied(&ids)).await
}

#[derive(Serialize)]
pub struct HowToConnect {
    /// Commands for a terminal inside WSL, and for one of Windows.
    wsl: String,
    windows: String,
}

#[tauri::command]
pub fn how_to_connect() -> AppResult<HowToConnect> {
    let dir = std::env::current_exe()?.parent().map(Path::to_path_buf).ok_or_else(|| AppError::invalid("exe"))?;
    let program = |name: &str| dir.join(name).to_string_lossy().into_owned();
    // Where WSL has the drives unless told otherwise; the script itself asks for it.
    let wsl = Wsl { distro: String::new(), mount: "/mnt/".into() };
    Ok(HowToConnect { wsl: format!("sh '{}' connect", wsl.to_unix(&program("docdazi.sh"))), windows: format!("'{}' connect", program("docdazi-cli.exe").replace('\\', "/")) })
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoundFolder {
    /// As it is kept in the lists; `None` when the folder is gone.
    path: Option<String>,
    /// The window that already shows it.
    window_label: Option<String>,
}

/// Looks a folder up before it is opened.
#[tauri::command]
pub fn find_folder(state: State<'_, AppState>, path: String) -> AppResult<FoundFolder> {
    let path = pathkey::normalize(&path)?;
    if !path.is_dir() {
        return Ok(FoundFolder { path: None, window_label: None });
    }
    let path = path.to_string_lossy().into_owned();
    Ok(FoundFolder { window_label: state.coordinator().folder_window(&path), path: Some(path) })
}

fn recent_changed(app: &AppHandle, changed: std::io::Result<Recent>) -> AppResult<Recent> {
    let recent = changed.map_err(|e| AppError::io_at(e, "recent.json"))?;
    broadcast(app, "recent-changed", &recent);
    Ok(recent)
}

#[tauri::command]
pub fn add_recent_folder(app: AppHandle, state: State<'_, AppState>, path: String) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.add_recent_folder(&path))
}

#[tauri::command]
pub fn remove_recent_folder(app: AppHandle, state: State<'_, AppState>, path: String) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.remove_recent_folder(&path))
}

#[tauri::command]
pub fn clear_recent_folders(app: AppHandle, state: State<'_, AppState>) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.clear_recent_folders())
}

#[tauri::command]
pub fn remember_folder_tabs(state: State<'_, AppState>, path: String, snapshot: Snapshot) -> AppResult<()> {
    state.services.store.remember_folder_tabs(&path, snapshot).map_err(|e| AppError::io_at(e, "folders.json"))
}

#[tauri::command]
pub fn folder_tabs(state: State<'_, AppState>, path: String) -> Option<Snapshot> {
    state.services.store.folder_tabs(&path)
}

#[tauri::command]
pub fn remove_recent_file(app: AppHandle, state: State<'_, AppState>, path: String) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.remove_recent(&path))
}

#[tauri::command]
pub fn clear_recent_files(app: AppHandle, state: State<'_, AppState>) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.clear_recent())
}

#[tauri::command]
pub fn toggle_favorite(app: AppHandle, state: State<'_, AppState>, path: String) -> AppResult<Recent> {
    recent_changed(&app, state.services.store.toggle_favorite(&path))
}

// Notes (notes.rs)

/// Lines of `files` that contain `query`.
#[tauri::command]
pub async fn search_files(state: State<'_, AppState>, files: Vec<String>, query: String) -> AppResult<Vec<Hit>> {
    blocking(&state.services, move |_| Ok(notes::search(&files, &query))).await
}

#[tauri::command]
pub async fn find_mentions(state: State<'_, AppState>, path: String, files: Vec<String>, beside: bool) -> AppResult<Vec<Hit>> {
    blocking(&state.services, move |_| notes::mentions(&path, &files, beside)).await
}

/// The first of `paths` that is a file.
#[tauri::command]
pub fn first_file(paths: Vec<String>) -> Option<String> {
    paths.into_iter().find(|path| Path::new(path).is_file())
}

#[tauri::command]
pub async fn create_note(state: State<'_, AppState>, path: String, text: String) -> AppResult<()> {
    blocking(&state.services, move |s| {
        notes::create_note(&path, &text)?;
        s.made(&pathkey::normalize(&path)?)
    })
    .await
}

#[tauri::command]
pub async fn duplicate_file(state: State<'_, AppState>, path: String, word: String, text: Option<String>, line_ending: LineEnding, encoding: Encoding) -> AppResult<String> {
    blocking(&state.services, move |s| {
        let copy = notes::duplicate(&path, &word, text.as_deref(), Format { line_ending, encoding })?;
        s.made(Path::new(&copy))?;
        Ok(copy)
    })
    .await
}

#[tauri::command]
pub async fn copy_file(state: State<'_, AppState>, from: String, to: String) -> AppResult<()> {
    blocking(&state.services, move |s| {
        notes::copy(&from, &to)?;
        s.made(&pathkey::normalize(&to)?)
    })
    .await
}

/// `data` is the image in base64.
#[tauri::command]
pub async fn save_image(state: State<'_, AppState>, doc_path: String, extension: String, data: String) -> AppResult<String> {
    use base64::Engine;
    let bytes = base64::engine::general_purpose::STANDARD.decode(data).map_err(|e| AppError::invalid(e.to_string()))?;
    let now = chrono::Local::now().naive_local();
    blocking(&state.services, move |s| {
        let place = notes::save_image(&doc_path, &extension, &bytes, now)?;
        s.made_beside(&doc_path, &place)?;
        Ok(place)
    })
    .await
}

#[tauri::command]
pub async fn add_image(state: State<'_, AppState>, doc_path: String, image: String) -> AppResult<String> {
    blocking(&state.services, move |s| {
        let place = notes::add_image(&doc_path, &image)?;
        s.made_beside(&doc_path, &place)?;
        Ok(place)
    })
    .await
}

// Version history (history.rs)

#[tauri::command]
pub async fn file_versions(state: State<'_, AppState>, path: String) -> AppResult<Versions> {
    blocking(&state.services, move |s| s.versions(&path)).await
}

#[tauri::command]
pub async fn version_text(state: State<'_, AppState>, path: String, time: u64) -> AppResult<String> {
    blocking(&state.services, move |s| s.history.text(&pathkey::resolve(&path)?.key, time)).await
}

/// Puts an earlier version over a file that cannot be read as text.
#[tauri::command]
pub async fn restore_version(state: State<'_, AppState>, path: String, time: u64) -> AppResult<()> {
    blocking(&state.services, move |s| s.restore_version(&path, time)).await
}

/// Keeps the text on screen before an earlier version takes its place.
#[tauri::command]
pub async fn keep_version(state: State<'_, AppState>, path: String, text: String) -> AppResult<()> {
    blocking(&state.services, move |s| s.keep_version(&path, &text)).await
}

/// Earlier versions of files with keys that could not be deleted, each told to one window once (`history-left`).
#[tauri::command]
pub fn take_history_left(state: State<'_, AppState>) -> Vec<String> {
    state.services.history.take_left()
}

#[tauri::command]
pub fn is_dir(path: String) -> bool {
    Path::new(&path).is_dir()
}

// The web, terminals, slides and paper

#[tauri::command]
pub async fn fetch_page(url: String) -> AppResult<Page> {
    web::fetch(&url).await
}

#[tauri::command]
pub fn list_terminals() -> Vec<Terminal> {
    terminal::terminals()
}

/// Where commands run when no folder is named: the user's own.
fn folder_or_home(app: &AppHandle, folder: Option<String>) -> AppResult<PathBuf> {
    folder.map_or_else(|| app.path().home_dir().map_err(|e| AppError::new("io", e.to_string())), |folder| pathkey::normalize(&folder))
}

#[tauri::command]
pub fn open_terminal(app: AppHandle, folder: Option<String>, terminal: Option<String>) -> AppResult<()> {
    terminal::open(&folder_or_home(&app, folder)?, terminal.as_deref())
}

/// Runs a script the user agreed to: the file `path`, or `text` itself when there is none. What it
/// prints goes to every window, as its tab may move to another one: `run-output { id, text }`, then
/// `run-ended { id, status }`.
#[tauri::command]
pub async fn run_script(app: AppHandle, state: State<'_, AppState>, id: String, shell: Shell, text: String, path: Option<String>, folder: Option<String>) -> AppResult<()> {
    let folder = folder_or_home(&app, folder)?;
    let path = path.as_deref().map(pathkey::normalize).transpose()?;
    let (emitter, name) = (app.clone(), id.clone());
    state.runs.start(&id, shell, &text, path.as_deref(), &folder, move |said| match said {
        Said::Output(text) => broadcast(&emitter, "run-output", &serde_json::json!({ "id": name, "text": text })),
        Said::Ended(status) => broadcast(&emitter, "run-ended", &serde_json::json!({ "id": name, "status": status })),
    })
}

#[tauri::command]
pub async fn stop_run(state: State<'_, AppState>, id: String) -> AppResult<()> {
    state.runs.stop(&id);
    Ok(())
}

#[tauri::command]
pub fn set_fullscreen(app: AppHandle, window_label: String, fullscreen: bool) -> AppResult<()> {
    window(&app, &window_label)?.set_fullscreen(fullscreen).map_err(|e| AppError::new("io", e.to_string()))
}

/// The page as it prints now, as a PDF. `letter`: US Letter instead of A4.
#[tauri::command]
pub async fn print_pdf(app: AppHandle, state: State<'_, AppState>, window_label: String, path: String, letter: bool) -> AppResult<()> {
    let path = pathkey::normalize(&path)?;
    print::to_pdf(&window(&app, &window_label)?, &path, letter).await?;
    blocking(&state.services, move |s| s.made(&path)).await
}

// Updates (update.rs); installing one is `request_quit` with the reason "update"

#[tauri::command]
pub fn update_installable() -> bool {
    update::installable()
}

#[tauri::command]
pub fn ready_update(app: AppHandle) -> Option<String> {
    update::ready(&app)
}

#[tauri::command]
pub async fn download_update(app: AppHandle) -> AppResult<Option<String>> {
    update::download(&app).await
}

#[tauri::command]
pub fn just_updated(app: AppHandle) -> AppResult<bool> {
    update::just_updated(&app)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    #[test]
    fn asset_paths() {
        assert_eq!(asset_path("/docs/a/readme.md", "img/x%20y.png?v=1#top").unwrap(), PathBuf::from("/docs/a/img/x y.png"));
        assert_eq!(asset_path("/docs/a/readme.md", "../pic.svg").unwrap(), PathBuf::from("/docs/pic.svg"));
        assert_eq!(asset_path("/docs/a/readme.md", "file:///tmp/p.jpg").unwrap(), PathBuf::from("/tmp/p.jpg"));
        assert_eq!(asset_path("/docs/a/readme.md", "https://x/p.png").unwrap_err().code, "invalid-argument");
        assert_eq!(asset_path("/docs/a/readme.md", "notes.md").unwrap_err().code, "not-an-image");
    }
}

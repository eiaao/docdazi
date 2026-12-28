//! Listens for what the command line and the waiting AIs write under `inbox` (inbox.rs), for as long as the
//! app runs: the Windows app itself (talk.rs), and for the macOS app its helper (serve.rs).

use crate::error::AppResult;
use crate::inbox::{Inbox, Presence};
use notify::{RecursiveMode, Watcher as _};
use std::path::Path;
use std::sync::mpsc;
use std::time::Duration;

/// A session falls silent without a sign: while there is one that spoke, it is looked for this often.
const LOOK: Duration = Duration::from_secs(2);
/// What comes together is read together.
const SETTLE: Duration = Duration::from_millis(30);

/// The state of the book and of each session, to see whether something is news.
pub type News = (u64, Vec<(String, Presence, u64)>);

pub fn news(inbox: &Inbox) -> AppResult<News> {
    let sessions = inbox.listen()?.into_iter().map(|(session, presence)| (session.key, presence, session.at)).collect();
    Ok((inbox.rev(), sessions))
}

/// `hear` takes in what came and says how things are; `tell` is called when that is news.
pub fn listen(dir: &Path, hear: impl Fn() -> AppResult<News> + Send + 'static, tell: impl Fn() + Send + 'static) -> notify::Result<()> {
    let (sender, heard) = mpsc::channel();
    let mut watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
        if let Err(err) = event {
            eprintln!("DocDazi: inbox: {err}");
        }
        // Fails only when the thread below is gone, with the app.
        let _ = sender.send(());
    })?;
    watcher.watch(&dir.join("in"), RecursiveMode::NonRecursive)?;
    watcher.watch(&dir.join("sessions"), RecursiveMode::Recursive)?;
    std::thread::spawn(move || {
        // Moved in: it listens as long as it lives.
        let _watcher = watcher;
        let mut before = None;
        loop {
            let now = match hear() {
                Ok(now) => Some(now),
                Err(err) => {
                    eprintln!("DocDazi: inbox: {err}");
                    None
                }
            };
            if now.is_some() && now != before {
                tell();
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

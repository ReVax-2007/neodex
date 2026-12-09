//! Claude plan usage (neodex_core::claude), polled in the background and sent to the UI as
//! `claude-usage` events. The token stays in neodex_core and goes only to api.anthropic.com.

use std::sync::Mutex;

use neodex_core::claude::{Poller, Usage, FOCUSED_EVERY, HIDDEN_EVERY, UNFOCUSED_EVERY};
use tauri::{AppHandle, Emitter, Manager, State};

/// Latest result, so a freshly mounted UI doesn't wait for the next poll.
#[derive(Default)]
pub struct Latest(Mutex<Option<Usage>>);

#[tauri::command]
pub fn claude_usage(latest: State<'_, Latest>) -> Option<Usage> {
    latest.0.lock().unwrap().clone()
}

pub fn spawn_poller(app: AppHandle) {
    std::thread::Builder::new()
        .name("claude-usage".into())
        .spawn(move || {
            let mut poller = Poller::default();
            loop {
                let (usage, hold) = poller.poll();
                *app.state::<Latest>().0.lock().unwrap() = Some(usage.clone());
                let _ = app.emit("claude-usage", usage);
                match hold {
                    // Rate limited: wait it out even if the window comes to the front.
                    Some(wait) => std::thread::sleep(wait),
                    None => crate::stats::pace(&app, |a| {
                        use crate::stats::Activity::*;
                        match a {
                            Focused => FOCUSED_EVERY,
                            Unfocused => UNFOCUSED_EVERY,
                            Hidden => HIDDEN_EVERY,
                        }
                    }),
                }
            }
        })
        .expect("failed to start claude usage thread");
}

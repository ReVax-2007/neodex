//! Pushes the shared core's stats to the UI. Samples every 2 s while the window is focused,
//! 5 s when it isn't, 30 s while it's hidden or minimized. Also owns the shared
//! window-activity check the other background watchers pace themselves with.

use std::time::{Duration, Instant};

use neodex_core::stats::{self, ProcMatch, Sampler, SystemInfo};
use tauri::{AppHandle, Emitter, Manager};

// ── Window activity, shared by every background watcher ──

/// How much the user can currently see of neoDEX.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Activity {
    Focused,
    /// Visible but another app is in front (or the window is on another Space).
    Unfocused,
    /// Minimized or hidden (⌘H): nothing is on screen.
    Hidden,
}

pub fn activity(app: &AppHandle) -> Activity {
    let Some(w) = app.get_webview_window("main") else {
        return Activity::Focused;
    };
    let visible = w.is_visible().unwrap_or(true) && !w.is_minimized().unwrap_or(false);
    if !visible {
        Activity::Hidden
    } else if w.is_focused().unwrap_or(true) {
        Activity::Focused
    } else {
        Activity::Unfocused
    }
}

/// Sleep until `interval(activity)` has passed since the call. Re-checks the window every
/// second, so a slow hidden-window wait ends promptly once the window comes back.
pub fn pace(app: &AppHandle, interval: impl Fn(Activity) -> Duration) {
    let start = Instant::now();
    loop {
        let need = interval(activity(app));
        let spent = start.elapsed();
        if spent >= need {
            return;
        }
        std::thread::sleep((need - spent).min(Duration::from_secs(1)));
    }
}

fn sample_every(a: Activity) -> Duration {
    Duration::from_secs(match a {
        Activity::Focused => 2,
        Activity::Unfocused => 5,
        Activity::Hidden => 30,
    })
}

/// Processes matching the filter, from the latest sample (all of them, not just the top 8).
#[tauri::command]
pub fn find_processes(query: String, sort: Option<String>) -> Vec<ProcMatch> {
    stats::find_processes(&query, sort.as_deref().unwrap_or("cpu"))
}

/// Quit (SIGTERM) or force quit (SIGKILL) a process.
#[tauri::command]
pub fn kill_process(pid: u32, force: bool) -> Result<(), String> {
    stats::kill_process(pid, force)
}

/// Static machine facts, fetched once by the UI.
#[tauri::command(async)]
pub fn system_info() -> SystemInfo {
    stats::system_info()
}

pub fn spawn_sampler(app: AppHandle) {
    std::thread::Builder::new()
        .name("stats".into())
        .spawn(move || {
            let mut sampler = match Sampler::new() {
                Ok(s) => s,
                Err(e) => {
                    eprintln!("stats disabled: {e}");
                    return;
                }
            };
            loop {
                let _ = app.emit("stats", sampler.sample());
                pace(&app, sample_every);
            }
        })
        .expect("failed to start stats thread");
}

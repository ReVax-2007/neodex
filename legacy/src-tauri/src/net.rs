//! Network status (neodex_core::net), sampled every 2 s while the window is focused, 5 s
//! when it isn't, 30 s while hidden, and sent to the UI as `net` events.

use std::time::Duration;

use tauri::{AppHandle, Emitter};

fn sample_every(a: crate::stats::Activity) -> Duration {
    use crate::stats::Activity::*;
    Duration::from_secs(match a {
        Focused => 2,
        Unfocused => 5,
        Hidden => 30,
    })
}

pub fn spawn_sampler(app: AppHandle) {
    std::thread::Builder::new()
        .name("net".into())
        .spawn(move || {
            let Ok(mut sampler) = neodex_core::net::Sampler::new() else {
                return;
            };
            loop {
                crate::stats::pace(&app, sample_every);
                let _ = app.emit("net", sampler.sample());
            }
        })
        .expect("failed to start net thread");
}

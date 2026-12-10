//! More than one window: ⌘N, moving a tab into a window of its own, and routing menu
//! actions and opened files to the window you're using. Every window runs the same UI;
//! "main" is the first, and the only one that saves the session for the next launch.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

use serde::Serialize;
use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager, Runtime, WebviewUrl, WebviewWindow, WebviewWindowBuilder, Window};

use crate::open::OpenRequest;

/// What each new window opens with (a moved tab, or a folder), until its UI asks.
#[derive(Default)]
pub struct Starts(Mutex<HashMap<String, Value>>);

/// The window you used last: menu actions and opened files go there.
static CURRENT: Mutex<String> = Mutex::new(String::new());

/// The window to act in: the one used last, else main, else any.
pub fn current<R: Runtime>(app: &AppHandle<R>) -> Option<WebviewWindow<R>> {
    let label = CURRENT.lock().unwrap().clone();
    app.get_webview_window(&label)
        .or_else(|| app.get_webview_window("main"))
        .or_else(|| app.webview_windows().into_values().next())
}

/// Send an event to the window you're using.
pub fn emit_current<S: Serialize + Clone>(app: &AppHandle, event: &str, payload: S) {
    if let Some(w) = current(app) {
        let _ = w.emit_to(w.label(), event, payload);
    }
}

pub fn focus<R: Runtime>(w: &WebviewWindow<R>) {
    let _ = w.unminimize();
    let _ = w.show();
    let _ = w.set_focus();
}

/// First free label "w2", "w3"… (the UI numbers a window's panes from its label).
fn next_label(app: &AppHandle) -> String {
    (2..).map(|n| format!("w{n}")).find(|l| app.get_webview_window(l).is_none()).unwrap()
}

/// A new window. `payload` is handed to it once its UI loads (`window_adopt`); `x`, `y` put
/// its top-left corner at that screen point (a tab dragged out of a window).
#[tauri::command]
pub async fn window_new(
    app: AppHandle,
    starts: tauri::State<'_, Starts>,
    payload: Value,
    x: Option<f64>,
    y: Option<f64>,
) -> Result<(), String> {
    let label = next_label(&app);
    starts.0.lock().unwrap().insert(label.clone(), payload);
    let mut b = WebviewWindowBuilder::new(&app, &label, WebviewUrl::default())
        .title("neoDEX")
        .inner_size(1400.0, 900.0)
        .min_inner_size(900.0, 560.0)
        .transparent(true);
    #[cfg(target_os = "macos")]
    {
        b = b.title_bar_style(tauri::TitleBarStyle::Overlay).hidden_title(true);
    }
    b = match (x, y) {
        (Some(x), Some(y)) => b.position(x, y),
        _ => b.center(),
    };
    let w = b.build().map_err(|e| {
        starts.0.lock().unwrap().remove(&label);
        e.to_string()
    })?;
    apply_blur(&w, BLUR.load(Ordering::Relaxed));
    focus(&w);
    Ok(())
}

/// The calling window's start: a moved tab or a folder (null for main, or once taken).
#[tauri::command]
pub fn window_adopt(window: Window, starts: tauri::State<'_, Starts>) -> Option<Value> {
    starts.0.lock().unwrap().remove(window.label())
}

/// Close the calling window (its UI already asked about running programs and unsaved files).
#[tauri::command]
pub fn window_close(window: Window) {
    let _ = window.destroy();
}

/// The window's last tab closed: close the window if others are open (true), else leave it.
#[tauri::command]
pub fn window_close_if_others(app: AppHandle, window: Window) -> bool {
    if app.webview_windows().len() > 1 {
        let _ = window.destroy();
        true
    } else {
        false
    }
}

/// Window events: focus tracking, closing one of several windows, cleaning up after one.
pub fn on_event(window: &Window, event: &tauri::WindowEvent) {
    use tauri::WindowEvent::*;
    let app = window.app_handle();
    match event {
        Focused(true) => {
            *CURRENT.lock().unwrap() = window.label().to_string();
            crate::macos::set_secure_input(SECURE.load(Ordering::Relaxed));
        }
        // Secure input only while neoDEX is in front (focus moving between neoDEX windows
        // turns it straight back on).
        Focused(false) => crate::macos::set_secure_input(false),
        CloseRequested { api, .. } => {
            api.prevent_close();
            if app.webview_windows().len() > 1 {
                // Just this one, once its UI has asked about running programs.
                let _ = window.emit_to(window.label(), "window-close-requested", ());
            } else {
                // The only window: quitting (after the UI saves the session).
                crate::request_quit(app);
            }
        }
        Destroyed => {
            crate::pty::kill_window_sessions(app, window.label());
            app.state::<crate::pty::Unsaved>().forget(window.label());
            app.state::<Starts>().0.lock().unwrap().remove(window.label());
        }
        _ => {}
    }
}

// ── Files, folders and links opened from macOS ──────────────────────────────────────

/// Requests that arrived before the UI could take them (neoDEX launched by opening one).
#[derive(Default)]
pub struct Opens {
    ready: AtomicBool,
    queue: Mutex<Vec<OpenRequest>>,
}

/// Open a tab for `req` in the window you're using, and bring it to the front.
pub fn deliver(app: &AppHandle, req: OpenRequest) {
    let opens = app.state::<Opens>();
    if !opens.ready.load(Ordering::SeqCst) {
        opens.queue.lock().unwrap().push(req);
        return;
    }
    emit_current(app, "open-request", req);
    if let Some(w) = current(app) {
        focus(&w);
    }
}

/// The main window's UI is up: hand over what was opened meanwhile, and take the rest as
/// events.
#[tauri::command]
pub fn opens_take(opens: tauri::State<'_, Opens>) -> Vec<OpenRequest> {
    opens.ready.store(true, Ordering::SeqCst);
    std::mem::take(&mut *opens.queue.lock().unwrap())
}

/// URLs macOS hands the app: `ssh://` links, scripts and folders opened with neoDEX.
pub fn open_urls(app: &AppHandle, urls: &[tauri::Url]) {
    let home = std::env::var_os("HOME").map(std::path::PathBuf::from).unwrap_or_default();
    for url in urls {
        match crate::open::from_url(url.as_str(), &home) {
            Some(req) => deliver(app, req),
            None => eprintln!("neodex: can't open {url}"),
        }
    }
}

// ── Secure Keyboard Entry and background blur ───────────────────────────────────────

/// Secure Keyboard Entry is on (applied while a neoDEX window has focus).
pub static SECURE: AtomicBool = AtomicBool::new(false);
static BLUR: AtomicBool = AtomicBool::new(false);

/// Turn Secure Keyboard Entry on or off; returns the new state.
#[tauri::command]
pub fn secure_input_toggle(app: AppHandle) -> bool {
    let on = !SECURE.fetch_xor(true, Ordering::SeqCst);
    crate::macos::set_secure_input(on);
    crate::rebuild_menu(&app);
    on
}

/// Blur what's behind the window (with `background-opacity` below 1).
fn apply_blur<R: Runtime>(w: &WebviewWindow<R>, on: bool) {
    #[cfg(target_os = "macos")]
    {
        use window_vibrancy::{apply_vibrancy, clear_vibrancy, NSVisualEffectMaterial, NSVisualEffectState};
        let w2 = w.clone();
        let _ = w.run_on_main_thread(move || {
            let _ = if on {
                apply_vibrancy(&w2, NSVisualEffectMaterial::UnderWindowBackground, Some(NSVisualEffectState::Active), None)
                    .map(|_| true)
            } else {
                clear_vibrancy(&w2)
            };
        });
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (w, on);
}

pub fn set_blur(app: &AppHandle, on: bool) {
    if BLUR.swap(on, Ordering::Relaxed) == on {
        return;
    }
    for w in app.webview_windows().values() {
        apply_blur(w, on);
    }
}

/// "Make neoDEX the Default Terminal" (the UI confirms first; never called otherwise).
#[tauri::command]
pub fn make_default_terminal(app: AppHandle) -> Result<String, String> {
    let id = app.config().identifier.clone();
    crate::macos::make_default_terminal(&id)?;
    Ok(match crate::macos::default_ssh_handler() {
        Some(h) if h.eq_ignore_ascii_case(&id) => "neoDEX now opens shell scripts and ssh:// links.".into(),
        _ => "Asked macOS to open shell scripts and ssh:// links with neoDEX. If it asked you to confirm, choose neoDEX.".into(),
    })
}

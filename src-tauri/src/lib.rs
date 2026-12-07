mod about;
mod approvals;
mod claude;
mod commands;
mod config;
mod cli;
mod fs;
mod http;
mod keys;
mod macos;
mod net;
mod open;
mod power;
mod pty;
mod stats;
mod tasks;
mod tmux;
mod windows;

use std::path::PathBuf;

use tauri::menu::{Menu, MenuItem};
use tauri::{AppHandle, Emitter, Manager};

/// Directory the first terminal starts in: the path argument, else the directory
/// `neodex` was run from, or $HOME when launched from Finder (cwd `/`).
pub struct StartDir(pub PathBuf);

fn start_dir() -> PathBuf {
    let home = std::env::var_os("HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| "/".into());
    if let Some(arg) = std::env::args_os().nth(1).map(PathBuf::from) {
        if arg.is_dir() {
            return arg.canonicalize().unwrap_or(arg);
        }
    }
    match std::env::current_dir() {
        Ok(d) if d != *"/" => d,
        _ => home,
    }
}

const QUIT_ID: &str = "neodex-quit";

/// Quit now, or, while a window has unsaved edits, ask there (its UI saves or discards,
/// then calls `quit_app`).
pub(crate) fn request_quit(app: &AppHandle) {
    match app.state::<pty::Unsaved>().first() {
        Some(label) => {
            let w = app.get_webview_window(&label).or_else(|| windows::current(app));
            if let Some(w) = w {
                windows::focus(&w);
                let _ = w.emit_to(w.label(), "quit-requested", ());
            }
        }
        None => exit_soon(app),
    }
}

/// Quit after giving the UI a moment to save the session (`before-quit`: pane scrollback).
fn exit_soon(app: &AppHandle) {
    let _ = app.emit("before-quit", ());
    let app = app.clone();
    std::thread::spawn(move || {
        std::thread::sleep(std::time::Duration::from_millis(200));
        app.exit(0);
    });
}

/// This window saved or deliberately discarded its edits: quit, or ask the next window that
/// has some.
#[tauri::command]
fn quit_app(app: AppHandle, window: tauri::Window) {
    app.state::<pty::Unsaved>().forget(window.label());
    request_quit(&app);
}

/// The shortcuts in effect, for rebuilding the menu (secure input toggled, config changed).
static BINDINGS: std::sync::Mutex<Vec<keys::Binding>> = std::sync::Mutex::new(Vec::new());

/// The config file changed (or neoDEX started): menu shortcuts and background blur.
pub(crate) fn config_changed(app: &AppHandle, state: &config::ConfigState) {
    *BINDINGS.lock().unwrap() = state.bindings.clone();
    rebuild_menu(app);
    windows::set_blur(app, state.config.background_blur.unwrap_or(false));
}

pub(crate) fn rebuild_menu(app: &AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        let bindings = BINDINGS.lock().unwrap().clone();
        match menu(&handle, &bindings) {
            Ok(m) => {
                let _ = handle.set_menu(m);
            }
            Err(e) => eprintln!("neodex: menu: {e}"),
        }
    });
}

/// neoDEX's menu, with each action's shortcut from the keybindings in effect. Built by hand
/// rather than from `Menu::default` because two default items act behind the UI's back:
/// Quit calls `NSApp terminate:` (skipping the unsaved edits check) and Close Window (⌘W)
/// closes the whole window instead of one pane.
fn menu(app: &AppHandle, bindings: &[keys::Binding]) -> tauri::Result<Menu<tauri::Wry>> {
    use tauri::menu::{CheckMenuItem, IsMenuItem, PredefinedMenuItem as P, Submenu};
    let item = |id: &str| -> tauri::Result<MenuItem<tauri::Wry>> {
        let &(id, label, _) = keys::ACTIONS.iter().find(|(i, ..)| *i == id).expect("known action");
        MenuItem::with_id(app, id, label, true, keys::menu_shortcut(bindings, id))
    };
    let sep = || P::separator(app);
    let secure = CheckMenuItem::with_id(
        app,
        "secure-input",
        "Secure Keyboard Entry",
        true,
        windows::SECURE.load(std::sync::atomic::Ordering::Relaxed),
        keys::menu_shortcut(bindings, "secure-input"),
    )?;
    let sub = |title: &str, items: &[&dyn IsMenuItem<tauri::Wry>]| Submenu::with_items(app, title, true, items);
    Menu::with_items(
        app,
        &[
            &sub(
                "neoDEX",
                &[
                    &P::about(app, None, None)?,
                    &sep()?,
                    &secure,
                    &item("make-default")?,
                    &sep()?,
                    &P::services(app, None)?,
                    &sep()?,
                    &P::hide(app, None)?,
                    &P::hide_others(app, None)?,
                    &P::show_all(app, None)?,
                    &sep()?,
                    &MenuItem::with_id(app, QUIT_ID, "Quit neoDEX", true, Some("CmdOrCtrl+Q"))?,
                ],
            )?,
            &sub(
                "Shell",
                &[
                    &item("new-window")?,
                    &item("new-tab")?,
                    &item("split-right")?,
                    &item("split-down")?,
                    &item("reopen")?,
                    &sep()?,
                    &item("move-tab-to-window")?,
                    &sep()?,
                    &item("close")?,
                ],
            )?,
            &sub(
                "Edit",
                &[
                    &P::undo(app, None)?,
                    &P::redo(app, None)?,
                    &sep()?,
                    &P::cut(app, None)?,
                    &P::copy(app, None)?,
                    &P::paste(app, None)?,
                    &P::select_all(app, None)?,
                    &sep()?,
                    &item("find")?,
                    &item("find-next")?,
                    &item("find-prev")?,
                    &sep()?,
                    &item("copy-output")?,
                    &item("clear")?,
                ],
            )?,
            &sub(
                "View",
                &[
                    &item("palette")?,
                    &item("terminal-only")?,
                    &item("zoom-pane")?,
                    &item("equalize")?,
                    &item("broadcast")?,
                    &sep()?,
                    &item("next-tab")?,
                    &item("prev-tab")?,
                    &item("next-pane")?,
                    &item("prev-pane")?,
                    &sep()?,
                    &item("font-bigger")?,
                    &item("font-smaller")?,
                    &item("font-reset")?,
                    &sep()?,
                    &P::fullscreen(app, None)?,
                ],
            )?,
            &sub("Window", &[&P::minimize(app, None)?, &P::maximize(app, None)?])?,
        ],
    )
}

/// A macOS notification (a long command finished, a program wants attention) while neoDEX
/// is in the background.
#[tauri::command]
fn notify(app: AppHandle, title: String, body: String) -> Result<(), String> {
    use tauri_plugin_notification::NotificationExt;
    app.notification()
        .builder()
        .title(title)
        .body(body)
        .show()
        .map_err(|e| e.to_string())
}

/// Where the first terminal should open (see `StartDir`).
#[tauri::command]
fn get_start_dir(dir: tauri::State<'_, StartDir>) -> String {
    dir.0.to_string_lossy().into_owned()
}

/// ⌘W on the last pane: quit, asking first if files are unsaved.
#[tauri::command]
fn quit_request(app: AppHandle) {
    request_quit(&app);
}

pub fn run() {
    tauri::Builder::default()
        // Must be first: a second launch (`neodex` again) hands its directory to the running
        // app, which opens a tab there, and exits before starting anything of its own.
        .plugin(tauri_plugin_single_instance::init(|app, argv, cwd| {
            let dir = argv
                .get(1)
                .map(PathBuf::from)
                .filter(|p| p.is_dir())
                .unwrap_or_else(|| PathBuf::from(&cwd));
            windows::deliver(app, open::OpenRequest::Dir { path: dir });
        }))
        .plugin(
            tauri_plugin_global_shortcut::Builder::new()
                .with_handler(|app, _shortcut, event| {
                    if event.state == tauri_plugin_global_shortcut::ShortcutState::Pressed {
                        config::toggle_window(app);
                    }
                })
                .build(),
        )
        .plugin(tauri_plugin_notification::init())
        .manage(StartDir(start_dir()))
        .manage(pty::Sessions::default())
        .manage(pty::Unsaved::default())
        .manage(approvals::Pending::default())
        .manage(claude::Latest::default())
        .manage(cli::Cli::default())
        .manage(windows::Starts::default())
        .manage(windows::Opens::default())
        .setup(|app| {
            app.on_menu_event(|app, e| {
                let id = e.id().as_ref();
                if id == QUIT_ID {
                    request_quit(app);
                } else if id == "secure-input" {
                    windows::secure_input_toggle(app.clone());
                } else if keys::is_action(id) {
                    windows::emit_current(app, "menu", id);
                }
            });
            // Finder's "New neoDEX Tab Here" (Services menu, or right-click a folder).
            let handle = app.handle().clone();
            macos::register_services(move |paths| {
                for path in paths {
                    if let Some(req) = open::from_path(&path) {
                        windows::deliver(&handle, req);
                    }
                }
            });
            cli::init(app.handle());
            stats::spawn_sampler(app.handle().clone());
            net::spawn_sampler(app.handle().clone());
            approvals::spawn_server(app.handle().clone());
            claude::spawn_poller(app.handle().clone());
            tasks::spawn_watcher(app.handle().clone());
            config::spawn_watcher(app.handle().clone());
            Ok(())
        })
        .on_window_event(windows::on_event)
        .invoke_handler(tauri::generate_handler![
            quit_app,
            quit_request,
            get_start_dir,
            cli::cli_respond,
            about::about,
            config::config_get,
            config::config_create,
            config::theme_files,
            config::theme_file,
            commands::shell_commands,
            pty::pty_state,
            pty::pty_spawn,
            pty::pty_write,
            pty::pty_resize,
            pty::pty_kill,
            pty::pty_cwd,
            pty::pty_busy,
            pty::set_unsaved,
            pty::pty_pause,
            pty::pty_detach,
            pty::pty_attach,
            windows::window_new,
            windows::window_adopt,
            windows::window_close,
            windows::window_close_if_others,
            windows::opens_take,
            windows::secure_input_toggle,
            windows::make_default_terminal,
            tmux::tmux_sessions,
            fs::list_dir,
            fs::open_path,
            fs::path_kinds,
            notify,
            fs::folder_apps,
            fs::open_in_app,
            fs::read_text_file,
            fs::write_text_file,
            fs::read_binary_file,
            claude::claude_usage,
            stats::system_info,
            stats::find_processes,
            stats::kill_process,
            approvals::approval_respond,
            approvals::approval_pending,
            tasks::tasks_list,
            tasks::task_add,
            tasks::task_update,
            tasks::task_set_completed,
            tasks::task_delete,
            tasks::task_undo_delete,
        ])
        .build(tauri::generate_context!())
        .expect("error while building neoDEX")
        .run(|app, event| {
            // Files, folders and ssh:// links opened with neoDEX (Finder, `open`, a browser).
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Opened { urls } = &event {
                windows::open_urls(app, urls);
            }
            let _ = (app, event);
        });
}

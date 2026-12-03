mod about;
mod approvals;
mod claude;
mod commands;
mod config;
mod cli;
mod fs;
mod http;
mod net;
mod power;
mod pty;
mod stats;
mod tasks;

use std::path::PathBuf;

use tauri::menu::{Menu, MenuItem};
use tauri::{AppHandle, Emitter, Manager, WindowEvent};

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

/// Quit now, or, while a file tab has unsaved edits, ask the UI (which saves or
/// discards, then calls `quit_app`).
fn request_quit(app: &AppHandle) {
    if app.state::<pty::Unsaved>().get() {
        if let Some(w) = app.get_webview_window("main") {
            let _ = w.set_focus();
        }
        let _ = app.emit("quit-requested", ());
    } else {
        exit_soon(app);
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

/// Quit without asking: the UI has saved or deliberately discarded every edit.
#[tauri::command]
fn quit_app(app: AppHandle) {
    app.state::<pty::Unsaved>().set(false);
    exit_soon(&app);
}

/// Menu items whose action happens in the UI (sent as a `menu` event with the item id).
const UI_ITEMS: &[(&str, &str, &str)] = &[
    ("new-tab", "New Tab", "CmdOrCtrl+T"),
    ("split-right", "Split Right", "CmdOrCtrl+D"),
    ("split-down", "Split Down", "CmdOrCtrl+Shift+D"),
    ("close", "Close Pane or Tab", "CmdOrCtrl+W"),
    ("palette", "Command Palette…", "CmdOrCtrl+Shift+P"),
    ("next-tab", "Next Tab", "CmdOrCtrl+Shift+]"),
    ("prev-tab", "Previous Tab", "CmdOrCtrl+Shift+["),
    ("find", "Find…", "CmdOrCtrl+F"),
    ("find-next", "Find Next", "CmdOrCtrl+G"),
    ("find-prev", "Find Previous", "CmdOrCtrl+Shift+G"),
    ("font-bigger", "Bigger Text", "CmdOrCtrl+="),
    ("font-smaller", "Smaller Text", "CmdOrCtrl+-"),
    ("font-reset", "Actual Size", "CmdOrCtrl+0"),
    ("terminal-only", "Terminal Only", "CmdOrCtrl+B"),
    ("zoom-pane", "Zoom Pane", "CmdOrCtrl+Shift+Enter"),
    ("clear", "Clear Screen and Scrollback", "CmdOrCtrl+K"),
    ("copy-output", "Copy Last Command Output", "CmdOrCtrl+Shift+A"),
    ("reopen", "Reopen Closed Tab", "CmdOrCtrl+Shift+T"),
    ("broadcast", "Broadcast Input to Tab", "CmdOrCtrl+Alt+I"),
    ("equalize", "Equalize Panes", "CmdOrCtrl+Ctrl+0"),
];

/// neoDEX's menu. Built by hand rather than from `Menu::default` because two default
/// items act behind the UI's back: Quit calls `NSApp terminate:` (skipping the unsaved
/// edits check) and Close Window (⌘W) closes the whole app instead of one pane.
fn menu(app: &AppHandle) -> tauri::Result<Menu<tauri::Wry>> {
    use tauri::menu::{PredefinedMenuItem as P, Submenu};
    let item = |id: &str| -> tauri::Result<MenuItem<tauri::Wry>> {
        let &(id, label, key) = UI_ITEMS
            .iter()
            .find(|(i, ..)| *i == id)
            .expect("known menu item");
        MenuItem::with_id(app, id, label, true, Some(key))
    };
    let sep = || P::separator(app);
    Menu::with_items(
        app,
        &[
            &Submenu::with_items(
                app,
                "neoDEX",
                true,
                &[
                    &P::about(app, None, None)?,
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
            &Submenu::with_items(
                app,
                "Shell",
                true,
                &[
                    &item("new-tab")?,
                    &item("split-right")?,
                    &item("split-down")?,
                    &item("reopen")?,
                    &sep()?,
                    &item("close")?,
                ],
            )?,
            &Submenu::with_items(
                app,
                "Edit",
                true,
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
            &Submenu::with_items(
                app,
                "View",
                true,
                &[
                    &item("palette")?,
                    &item("terminal-only")?,
                    &item("zoom-pane")?,
                    &item("equalize")?,
                    &item("broadcast")?,
                    &sep()?,
                    &item("next-tab")?,
                    &item("prev-tab")?,
                    &sep()?,
                    &item("font-bigger")?,
                    &item("font-smaller")?,
                    &item("font-reset")?,
                    &sep()?,
                    &P::fullscreen(app, None)?,
                ],
            )?,
            &Submenu::with_items(
                app,
                "Window",
                true,
                &[&P::minimize(app, None)?, &P::maximize(app, None)?],
            )?,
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
            let _ = app.emit("open-dir", dir.to_string_lossy());
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.show();
                let _ = w.set_focus();
            }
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
        .setup(|app| {
            app.set_menu(menu(app.handle())?)?;
            app.on_menu_event(|app, e| {
                let id = e.id().as_ref();
                if id == QUIT_ID {
                    request_quit(app);
                } else if UI_ITEMS.iter().any(|(i, ..)| *i == id) {
                    let _ = app.emit("menu", id);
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
        .on_window_event(|window, event| {
            // Closing the only window quits (after the UI saves the session); with unsaved
            // edits, ask first.
            if let WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                request_quit(window.app_handle());
            }
        })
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
        .run(tauri::generate_context!())
        .expect("error while running neoDEX");
}

#[cfg(test)]
mod tests {
    /// Every menu shortcut parses (a bad one would stop the menu, and the app, from starting).
    #[test]
    fn menu_accelerators_parse() {
        for (id, _, accel) in super::UI_ITEMS {
            assert!(accel.parse::<muda::accelerator::Accelerator>().is_ok(), "{id}: {accel}");
        }
    }
}

//! Get It Done's tasks (neodex_core::tasks) as Tauri commands, plus `tasks-changed` events
//! whenever either app writes the database.

use std::time::Duration;

use neodex_core::tasks::{self, TaskList};
use tauri::{AppHandle, Emitter};

#[tauri::command(async)]
pub fn tasks_list() -> Result<TaskList, String> {
    tasks::tasks_list()
}

#[tauri::command(async)]
pub fn task_add(title: String, body: String, priority: String, due: String) -> Result<(), String> {
    tasks::task_add(title, body, priority, due)
}

#[tauri::command(async)]
pub fn task_update(id: i32, title: String, body: String, priority: String, due: String) -> Result<(), String> {
    tasks::task_update(id, title, body, priority, due)
}

#[tauri::command(async)]
pub fn task_set_completed(id: i32, completed: bool) -> Result<(), String> {
    tasks::task_set_completed(id, completed)
}

#[tauri::command(async)]
pub fn task_delete(id: i32) -> Result<(), String> {
    tasks::task_delete(id)
}

#[tauri::command(async)]
pub fn task_undo_delete() -> Result<Option<i32>, String> {
    tasks::task_undo_delete()
}

/// How often to look for outside writes: 2 s focused, 5 s unfocused, 30 s while the
/// window is hidden (the UI reloads anyway when the next check sees a change).
fn poll_every(a: crate::stats::Activity) -> Duration {
    use crate::stats::Activity::*;
    Duration::from_secs(match a {
        Focused => 2,
        Unfocused => 5,
        Hidden => 30,
    })
}

pub fn spawn_watcher(app: AppHandle) {
    std::thread::spawn(move || {
        let mut last = tasks::db_stamp();
        loop {
            crate::stats::pace(&app, poll_every);
            let now = tasks::db_stamp();
            if now != last {
                last = now;
                let _ = app.emit("tasks-changed", ());
            }
        }
    });
}

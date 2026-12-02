//! Tasks from Get It Done (the `get_it_done` TUI): neoDEX reads and writes the same SQLite
//! database, so both apps always show one list. Get It Done owns the schema (its SeaORM
//! migrations); neoDEX never creates or migrates it, and writes rows the way it does:
//! naive local times as `YYYY-MM-DD HH:MM:SS`, tags/contexts extracted from title + body,
//! deletes as a `deleted_at` stamp (its recycle bin).

use std::path::PathBuf;
use std::time::{Duration, SystemTime};

use chrono::{Datelike, Local, NaiveDate, NaiveDateTime, Weekday};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension};
use serde::Serialize;
use tauri::{AppHandle, Emitter};

const PRIORITIES: [&str; 3] = ["High", "Medium", "Low"];
const DB_TIME: &str = "%Y-%m-%d %H:%M:%S";

/// Where Get It Done keeps its database (`directories::ProjectDirs`, like the app itself).
fn db_path() -> Option<PathBuf> {
    directories::ProjectDirs::from("com", "bushidodojosoftware", "get_it_done")
        .map(|d| d.data_dir().join("tasks.db"))
}

fn open() -> Result<Connection, String> {
    let path = db_path().ok_or("Couldn't find the home folder")?;
    let db = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_WRITE)
        .map_err(|e| format!("Couldn't open {}: {e}", path.display()))?;
    // Get It Done may be writing at the same moment.
    db.busy_timeout(Duration::from_secs(3)).map_err(err)?;
    let cols: Vec<String> = db
        .prepare("SELECT name FROM pragma_table_info('tasks')")
        .and_then(|mut s| s.query_map([], |r| r.get(0))?.collect())
        .map_err(err)?;
    if !["deleted_at", "tags", "contexts"]
        .iter()
        .all(|c| cols.iter().any(|x| x == c))
    {
        return Err(
            "The task database is from an older Get It Done. Run get_it_done once to update it"
                .into(),
        );
    }
    Ok(db)
}

fn err(e: rusqlite::Error) -> String {
    format!("Task database error: {e}")
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Task {
    id: i32,
    title: String,
    body: String,
    priority: String,
    /// Local time, `YYYY-MM-DDTHH:MM:SS` (parsed as local time by JS `Date`).
    due: String,
    completed: bool,
    tags: Vec<String>,
    contexts: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskList {
    /// False until Get It Done has been run once and created its database.
    exists: bool,
    path: String,
    tasks: Vec<Task>,
    /// Tasks in Get It Done's recycle bin.
    deleted: i64,
}

fn parse_db_time(s: &str) -> Option<NaiveDateTime> {
    [
        "%Y-%m-%d %H:%M:%S%.f",
        "%Y-%m-%dT%H:%M:%S%.f",
        "%Y-%m-%d %H:%M",
    ]
    .iter()
    .find_map(|f| NaiveDateTime::parse_from_str(s, f).ok())
}

fn split(list: Option<String>) -> Vec<String> {
    list.unwrap_or_default()
        .split(',')
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

#[tauri::command(async)]
pub fn tasks_list() -> Result<TaskList, String> {
    let path = db_path().ok_or("Couldn't find the home folder")?;
    let shown = path.display().to_string();
    if !path.exists() {
        return Ok(TaskList {
            exists: false,
            path: shown,
            tasks: vec![],
            deleted: 0,
        });
    }
    let db = open()?;
    let mut stmt = db
        .prepare(
            "SELECT id, title, body, priority, due_date, completed, tags, contexts
             FROM tasks WHERE deleted_at IS NULL ORDER BY due_date",
        )
        .map_err(err)?;
    let tasks = stmt
        .query_map([], |r| {
            let due: String = r.get(4)?;
            Ok(Task {
                id: r.get(0)?,
                title: r.get(1)?,
                body: r.get::<_, Option<String>>(2)?.unwrap_or_default(),
                priority: r.get(3)?,
                due: parse_db_time(&due)
                    .map(|d| d.format("%Y-%m-%dT%H:%M:%S").to_string())
                    .unwrap_or(due),
                completed: r.get(5)?,
                tags: split(r.get(6)?),
                contexts: split(r.get(7)?),
            })
        })
        .and_then(|rows| rows.collect::<Result<Vec<_>, _>>())
        .map_err(err)?;
    let deleted = db
        .query_row(
            "SELECT COUNT(*) FROM tasks WHERE deleted_at IS NOT NULL",
            [],
            |r| r.get(0),
        )
        .map_err(err)?;
    Ok(TaskList {
        exists: true,
        path: shown,
        tasks,
        deleted,
    })
}

/// `#tag` / `@context` words, lowercased and de-duplicated, title first (as Get It Done does).
fn extract(marker: char, title: &str, body: &str) -> Option<String> {
    let mut out: Vec<String> = Vec::new();
    for text in [title, body] {
        let mut chars = text.chars().peekable();
        while let Some(c) = chars.next() {
            if c != marker {
                continue;
            }
            let mut word = String::new();
            while let Some(&n) = chars.peek() {
                if !(n.is_alphanumeric() || n == '_' || n == '-') {
                    break;
                }
                word.push(n);
                chars.next();
            }
            let word = word.to_lowercase();
            if !word.is_empty() && !out.contains(&word) {
                out.push(word);
            }
        }
    }
    (!out.is_empty()).then(|| out.join(","))
}

/// Due dates as Get It Done accepts them: `eod`/`eob`, `eow`, `eom`, a weekday name,
/// `YYYY-MM-DD HH:MM`; plus `today`, `tomorrow` and a bare `YYYY-MM-DD` (17:00).
/// Blank means end of today.
fn parse_due(input: &str, now: NaiveDateTime) -> Result<NaiveDateTime, String> {
    let s = input.trim().to_lowercase();
    let at = |d: NaiveDate, h: u32| {
        d.and_hms_opt(h, 0, 0)
            .ok_or_else(|| "Invalid date".to_string())
    };
    let today = now.date();
    let weekday = |w: Weekday| {
        let ahead =
            (w.num_days_from_monday() as i64 - today.weekday().num_days_from_monday() as i64 + 7)
                % 7;
        today + chrono::Duration::days(if ahead == 0 { 7 } else { ahead })
    };
    match s.as_str() {
        "" | "eod" | "eob" | "today" => at(today, 17),
        "tomorrow" => at(today + chrono::Duration::days(1), 9),
        "eow" => at(weekday(Weekday::Fri), 17),
        "eom" => {
            let first_next = if today.month() == 12 {
                NaiveDate::from_ymd_opt(today.year() + 1, 1, 1)
            } else {
                NaiveDate::from_ymd_opt(today.year(), today.month() + 1, 1)
            };
            at(
                first_next
                    .and_then(|d| d.pred_opt())
                    .ok_or("Invalid date")?,
                17,
            )
        }
        _ => {
            if let Ok(w) = s.parse::<Weekday>() {
                return at(weekday(w), 9); // "friday" or "fri"
            }
            if let Ok(d) = NaiveDateTime::parse_from_str(&s, "%Y-%m-%d %H:%M") {
                return Ok(d);
            }
            if let Ok(d) = NaiveDate::parse_from_str(&s, "%Y-%m-%d") {
                return at(d, 17);
            }
            Err(format!("\"{}\" isn't a due date. Use eod, eow, eom, a weekday, tomorrow, or YYYY-MM-DD HH:MM", input.trim()))
        }
    }
}

fn now() -> NaiveDateTime {
    Local::now().naive_local()
}

fn checked(title: &str, priority: &str) -> Result<(), String> {
    if title.trim().is_empty() {
        return Err("A task needs a title".into());
    }
    if !PRIORITIES.contains(&priority) {
        return Err(format!("Unknown priority {priority}"));
    }
    Ok(())
}

#[tauri::command(async)]
pub fn task_add(title: String, body: String, priority: String, due: String) -> Result<(), String> {
    checked(&title, &priority)?;
    let due = parse_due(&due, now())?;
    let title = title.trim();
    open()?
        .execute(
            "INSERT INTO tasks (title, body, priority, due_date, completed, tags, contexts)
             VALUES (?1, ?2, ?3, ?4, 0, ?5, ?6)",
            params![
                title,
                body,
                priority,
                due.format(DB_TIME).to_string(),
                extract('#', title, &body),
                extract('@', title, &body)
            ],
        )
        .map_err(err)?;
    Ok(())
}

#[tauri::command(async)]
pub fn task_update(
    id: i32,
    title: String,
    body: String,
    priority: String,
    due: String,
) -> Result<(), String> {
    checked(&title, &priority)?;
    let due = parse_due(&due, now())?;
    let title = title.trim();
    changed(open()?.execute(
        "UPDATE tasks SET title = ?2, body = ?3, priority = ?4, due_date = ?5, tags = ?6, contexts = ?7
         WHERE id = ?1 AND deleted_at IS NULL",
        params![
            id,
            title,
            body,
            priority,
            due.format(DB_TIME).to_string(),
            extract('#', title, &body),
            extract('@', title, &body)
        ],
    ))
}

#[tauri::command(async)]
pub fn task_set_completed(id: i32, completed: bool) -> Result<(), String> {
    changed(open()?.execute(
        "UPDATE tasks SET completed = ?2 WHERE id = ?1 AND deleted_at IS NULL",
        params![id, completed],
    ))
}

/// Move a task to Get It Done's recycle bin.
#[tauri::command(async)]
pub fn task_delete(id: i32) -> Result<(), String> {
    changed(open()?.execute(
        "UPDATE tasks SET deleted_at = ?2 WHERE id = ?1 AND deleted_at IS NULL",
        params![id, now().format(DB_TIME).to_string()],
    ))
}

/// Restore the most recently deleted task, like `u` in Get It Done. Returns its id.
#[tauri::command(async)]
pub fn task_undo_delete() -> Result<Option<i32>, String> {
    let db = open()?;
    let id: Option<i32> = db
        .query_row(
            "SELECT id FROM tasks WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC LIMIT 1",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(err)?;
    if let Some(id) = id {
        db.execute("UPDATE tasks SET deleted_at = NULL WHERE id = ?1", [id])
            .map_err(err)?;
    }
    Ok(id)
}

fn changed(r: rusqlite::Result<usize>) -> Result<(), String> {
    match r.map_err(err)? {
        0 => Err("That task no longer exists. It may have been deleted in Get It Done".into()),
        _ => Ok(()),
    }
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

/// Emit `tasks-changed` whenever the database (or its WAL) is written, by either app.
pub fn spawn_watcher(app: AppHandle) {
    let Some(path) = db_path() else { return };
    let wal = path.with_extension("db-wal");
    std::thread::spawn(move || {
        let stamp = || [&path, &wal].map(|p| std::fs::metadata(p).and_then(|m| m.modified()).ok());
        let mut last: [Option<SystemTime>; 2] = stamp();
        loop {
            crate::stats::pace(&app, poll_every);
            let now = stamp();
            if now != last {
                last = now;
                let _ = app.emit("tasks-changed", ());
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(s: &str) -> NaiveDateTime {
        NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M").unwrap()
    }

    #[test]
    fn due_shorthands() {
        let now = at("2026-11-26 10:30"); // a Thursday
        assert_eq!(parse_due("", now).unwrap(), at("2026-11-26 17:00"));
        assert_eq!(parse_due("eow", now).unwrap(), at("2026-11-27 17:00"));
        assert_eq!(parse_due("eom", now).unwrap(), at("2026-11-30 17:00"));
        assert_eq!(parse_due("Thursday", now).unwrap(), at("2026-12-03 09:00"));
        assert_eq!(parse_due("mon", now).unwrap(), at("2026-11-30 09:00"));
        assert_eq!(parse_due("tomorrow", now).unwrap(), at("2026-11-27 09:00"));
        assert_eq!(
            parse_due("2026-12-24 08:15", now).unwrap(),
            at("2026-12-24 08:15")
        );
        assert_eq!(
            parse_due("2026-12-24", now).unwrap(),
            at("2026-12-24 17:00")
        );
        assert!(parse_due("soonish", now).is_err());
        assert_eq!(
            parse_due("eom", at("2026-12-05 09:00")).unwrap(),
            at("2026-12-31 17:00")
        );
    }

    #[test]
    fn tags_and_contexts() {
        assert_eq!(
            extract('#', "Buy milk #Home #shop", "more #home #x-1").as_deref(),
            Some("home,shop,x-1")
        );
        assert_eq!(extract('@', "Call @phone", "").as_deref(), Some("phone"));
        assert_eq!(extract('#', "nothing # here", ""), None);
    }

    /// Against a database Get It Done created: `HOME=<temp home> cargo test -- --ignored`.
    #[test]
    #[ignore]
    fn round_trip_with_get_it_done_db() {
        let before = tasks_list().unwrap();
        assert!(before.exists);
        task_add(
            "Ship neoDEX #dev @mac".into(),
            "notes #release".into(),
            "High".into(),
            "eow".into(),
        )
        .unwrap();
        let list = tasks_list().unwrap();
        let t = list
            .tasks
            .iter()
            .find(|t| t.title == "Ship neoDEX #dev @mac")
            .unwrap();
        assert_eq!(
            (t.tags.clone(), t.contexts.clone()),
            (vec!["dev".into(), "release".into()], vec!["mac".into()])
        );
        let id = t.id;
        task_update(
            id,
            "Ship neoDEX #dev".into(),
            "".into(),
            "Low".into(),
            "2026-12-24 08:15".into(),
        )
        .unwrap();
        task_set_completed(id, true).unwrap();
        let t = tasks_list()
            .unwrap()
            .tasks
            .into_iter()
            .find(|t| t.id == id)
            .unwrap();
        assert!(
            t.completed
                && t.priority == "Low"
                && t.due == "2026-12-24T08:15:00"
                && t.contexts.is_empty()
        );
        task_delete(id).unwrap();
        assert!(task_delete(id).is_err());
        assert_eq!(tasks_list().unwrap().tasks.len(), before.tasks.len());
        assert_eq!(task_undo_delete().unwrap(), Some(id));
        assert_eq!(tasks_list().unwrap().tasks.len(), before.tasks.len() + 1);
    }
}

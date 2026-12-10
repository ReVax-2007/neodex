//! The shared core for Swift: a few C functions, results as JSON strings the caller
//! frees with `neodex_string_free`. See app/Sources/CNeodexCore/neodex_core.h.

use std::ffi::{c_char, CStr, CString};

use neodex_core::stats::{self, Sampler};
use neodex_core::approvals::{Approvals, Event};
use neodex_core::{about, claude, commands, fs, net, tasks};
use serde::Serialize;

fn out(json: String) -> *mut c_char {
    CString::new(json).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

fn arg(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    // SAFETY: the caller passes a NUL-terminated string that lives for the call.
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// A sampler, or null if stats can't be read. Free with `neodex_sampler_free`.
#[no_mangle]
pub extern "C" fn neodex_sampler_new() -> *mut Sampler {
    Sampler::new().map(|s| Box::into_raw(Box::new(s))).unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `s` came from `neodex_sampler_new` and isn't used after this.
#[no_mangle]
pub unsafe extern "C" fn neodex_sampler_free(s: *mut Sampler) {
    if !s.is_null() {
        drop(Box::from_raw(s));
    }
}

/// A snapshot (CPU, memory, battery, top processes) as JSON.
///
/// # Safety
/// `s` came from `neodex_sampler_new`; one thread at a time.
#[no_mangle]
pub unsafe extern "C" fn neodex_sample(s: *mut Sampler) -> *mut c_char {
    match s.as_mut() {
        Some(s) => out(serde_json::to_string(&s.sample()).unwrap_or_default()),
        None => std::ptr::null_mut(),
    }
}

/// The machine: model, chip, cores, as JSON.
#[no_mangle]
pub extern "C" fn neodex_system_info() -> *mut c_char {
    out(serde_json::to_string(&stats::system_info()).unwrap_or_default())
}

/// Processes whose name contains `query`, sorted by "cpu" or "mem", as JSON.
#[no_mangle]
pub extern "C" fn neodex_find_processes(query: *const c_char, sort: *const c_char) -> *mut c_char {
    out(serde_json::to_string(&stats::find_processes(&arg(query), &arg(sort))).unwrap_or_default())
}

/// Quit (or force quit) a process: null when done, else the reason it wasn't.
#[no_mangle]
pub extern "C" fn neodex_kill_process(pid: u32, force: bool) -> *mut c_char {
    match stats::kill_process(pid, force) {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => out(e),
    }
}

/// `{"ok": value}` or `{"error": "why"}`.
fn result<T: Serialize>(r: Result<T, String>) -> *mut c_char {
    out(match r {
        Ok(v) => serde_json::json!({ "ok": v }).to_string(),
        Err(e) => serde_json::json!({ "error": e }).to_string(),
    })
}

fn json<T: Serialize>(v: &T) -> *mut c_char {
    out(serde_json::to_string(v).unwrap_or_default())
}

// ── Network ──

/// A network sampler, or null. Free with `neodex_net_sampler_free`.
#[no_mangle]
pub extern "C" fn neodex_net_sampler_new() -> *mut net::Sampler {
    net::Sampler::new().map(|s| Box::into_raw(Box::new(s))).unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `s` came from `neodex_net_sampler_new` and isn't used after this.
#[no_mangle]
pub unsafe extern "C" fn neodex_net_sampler_free(s: *mut net::Sampler) {
    if !s.is_null() {
        drop(Box::from_raw(s));
    }
}

/// Interface, addresses, ping and traffic, as JSON. Blocks for the ping (up to 2 s) and,
/// now and then, the public-IP lookup (up to 10 s).
///
/// # Safety
/// `s` came from `neodex_net_sampler_new`; one thread at a time.
#[no_mangle]
pub unsafe extern "C" fn neodex_net_sample(s: *mut net::Sampler) -> *mut c_char {
    match s.as_mut() {
        Some(s) => json(&s.sample()),
        None => std::ptr::null_mut(),
    }
}

// ── Claude usage ──

#[no_mangle]
pub extern "C" fn neodex_claude_poller_new() -> *mut claude::Poller {
    Box::into_raw(Box::default())
}

/// # Safety
/// `p` came from `neodex_claude_poller_new` and isn't used after this.
#[no_mangle]
pub unsafe extern "C" fn neodex_claude_poller_free(p: *mut claude::Poller) {
    if !p.is_null() {
        drop(Box::from_raw(p));
    }
}

/// Fetch plan usage: `{"usage": …, "holdMs": n|null}`. `holdMs` is set while rate limited:
/// wait that long before polling again.
///
/// # Safety
/// `p` came from `neodex_claude_poller_new`; one thread at a time.
#[no_mangle]
pub unsafe extern "C" fn neodex_claude_poll(p: *mut claude::Poller) -> *mut c_char {
    let Some(p) = p.as_mut() else { return std::ptr::null_mut() };
    let (usage, hold) = p.poll();
    out(serde_json::json!({ "usage": usage, "holdMs": hold.map(|d| d.as_millis() as u64) }).to_string())
}

// ── Commands, About ──

/// Your shell's aliases and most used commands, as JSON. Takes about a second.
#[no_mangle]
pub extern "C" fn neodex_shell_commands() -> *mut c_char {
    json(&commands::read())
}

/// This Mac (model, chip, displays, shell, packages), as JSON. Takes about a second.
#[no_mangle]
pub extern "C" fn neodex_about(version: *const c_char) -> *mut c_char {
    json(&about::read(&arg(version)))
}

// ── Folders ── (`{"ok": …}` or `{"error": …}` where it can fail)

/// A folder's entries (folders first), its parent and its disk's use.
#[no_mangle]
pub extern "C" fn neodex_list_dir(path: *const c_char) -> *mut c_char {
    result(fs::list_dir(arg(path)))
}

/// Installed apps that can open a folder (Finder, editors, Git clients, terminals).
#[no_mangle]
pub extern "C" fn neodex_folder_apps() -> *mut c_char {
    json(&fs::folder_apps())
}

/// Open `dir` in an app from `neodex_folder_apps`.
#[no_mangle]
pub extern "C" fn neodex_open_in_app(app: *const c_char, dir: *const c_char) -> *mut c_char {
    result(fs::open_in_app(arg(app), arg(dir)))
}

// ── Get It Done tasks ── (each returns `{"ok": …}` or `{"error": …}`)

#[no_mangle]
pub extern "C" fn neodex_tasks_list() -> *mut c_char {
    result(tasks::tasks_list())
}

#[no_mangle]
pub extern "C" fn neodex_task_add(title: *const c_char, body: *const c_char, priority: *const c_char, due: *const c_char) -> *mut c_char {
    result(tasks::task_add(arg(title), arg(body), arg(priority), arg(due)))
}

#[no_mangle]
pub extern "C" fn neodex_task_update(id: i32, title: *const c_char, body: *const c_char, priority: *const c_char, due: *const c_char) -> *mut c_char {
    result(tasks::task_update(id, arg(title), arg(body), arg(priority), arg(due)))
}

#[no_mangle]
pub extern "C" fn neodex_task_set_completed(id: i32, completed: bool) -> *mut c_char {
    result(tasks::task_set_completed(id, completed))
}

/// Nanoseconds-since-epoch modification times of the database and its WAL (JSON array);
/// a change means either app wrote it.
/// Move a task to Get It Done's bin: {"ok": null} or {"error": "..."}.
#[no_mangle]
pub extern "C" fn neodex_task_delete(id: i32) -> *mut c_char {
    result(tasks::task_delete(id))
}

/// Restore the most recently binned task: {"ok": id | null} or {"error": "..."}.
#[no_mangle]
pub extern "C" fn neodex_task_undo_delete() -> *mut c_char {
    result(tasks::task_undo_delete())
}

#[no_mangle]
pub extern "C" fn neodex_tasks_stamp() -> *mut c_char {
    let ms = tasks::db_stamp().map(|t| {
        t.and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_nanos() as u64)
    });
    json(&ms)
}

/// {"ok": {"text": "..." | null, "size": n, "tooLarge": bool}} or {"error": "..."}.
#[no_mangle]
pub extern "C" fn neodex_read_text_file(path: *const c_char) -> *mut c_char {
    result(fs::read_text_file(&arg(path)))
}

/// {"ok": null} or {"error": "..."}.
#[no_mangle]
pub extern "C" fn neodex_write_text_file(path: *const c_char, text: *const c_char) -> *mut c_char {
    result(fs::write_text_file(&arg(path), &arg(text)))
}

// Agent permission requests: one server per process.

static APPROVALS: std::sync::OnceLock<std::sync::Arc<Approvals>> = std::sync::OnceLock::new();

/// A pointer the callback gets back unchanged; the caller keeps it alive for the process.
struct Ctx(*mut std::ffi::c_void);
// SAFETY: neodex_approvals_start's contract: ctx is usable from any thread.
unsafe impl Send for Ctx {}
unsafe impl Sync for Ctx {}

/// Starts listening for agents' permission hooks. `cb` gets {"request": {...}} or
/// {"closed": id} on a background thread; the string is only valid during the call.
/// Answers {"ok": null} or {"error": "..."} (port taken, already started).
#[no_mangle]
pub extern "C" fn neodex_approvals_start(
    cb: extern "C" fn(*const c_char, *mut std::ffi::c_void),
    ctx: *mut std::ffi::c_void,
) -> *mut c_char {
    if APPROVALS.get().is_some() {
        return result::<()>(Err("already started".into()));
    }
    let approvals = std::sync::Arc::new(Approvals::default());
    let ctx = Ctx(ctx);
    let started = approvals.serve(
        move |e| {
            let v = match e {
                Event::Request(r) => serde_json::json!({ "request": r }),
                Event::Closed(id) => serde_json::json!({ "closed": id }),
            };
            if let Ok(c) = CString::new(v.to_string()) {
                let ctx = &ctx;
                cb(c.as_ptr(), ctx.0);
            }
        },
        None,
    );
    // Only once it's listening: a failed start (port taken) can be tried again later.
    if started.is_ok() && APPROVALS.set(approvals).is_err() {
        return result::<()>(Err("already started".into()));
    }
    result(started)
}

/// Allow or deny request `id`: {"ok": null} or {"error": "..."}.
#[no_mangle]
pub extern "C" fn neodex_approvals_respond(id: u64, allow: bool) -> *mut c_char {
    match APPROVALS.get() {
        Some(a) => result(a.respond(id, allow)),
        None => result::<()>(Err("not started".into())),
    }
}

/// # Safety
/// `p` came from one of these functions (or is null).
#[no_mangle]
pub unsafe extern "C" fn neodex_string_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p));
    }
}

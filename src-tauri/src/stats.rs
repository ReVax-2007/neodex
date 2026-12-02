//! CPU, memory and process stats read in-process via sysinfo and pushed to the UI.
//! Samples every 2 s while the window is focused, 5 s when it isn't, 30 s while it's hidden
//! or minimized. Also owns the process actions (filter, quit) and the shared
//! window-activity check the other background watchers pace themselves with.

use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde::Serialize;
use sysinfo::{Components, ProcessRefreshKind, ProcessesToUpdate, System, Users};
use tauri::{AppHandle, Emitter, Manager};

const TOP_PROCESSES: usize = 8;
/// Most rows the process filter returns.
const MATCH_LIMIT: usize = 30;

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

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Proc {
    pid: u32,
    name: String,
    cpu: f32,
    mem: u64,
    mem_pct: f32,
}

/// Every process from the latest sample, kept for the filter command.
#[derive(Clone)]
struct ProcEntry {
    proc: Proc,
    uid: Option<u32>,
}

fn all_procs() -> &'static Mutex<Vec<ProcEntry>> {
    static ALL: OnceLock<Mutex<Vec<ProcEntry>>> = OnceLock::new();
    ALL.get_or_init(Default::default)
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProcMatch {
    pid: u32,
    name: String,
    cpu: f32,
    mem: u64,
    mem_pct: f32,
    user: Option<String>,
}

/// Processes whose name contains `query` (case-insensitive), busiest first by `sort`
/// ("cpu" or "mem"), at most `limit`.
fn filter_procs<'a>(
    all: &'a [ProcEntry],
    query: &str,
    sort: &str,
    limit: usize,
) -> Vec<&'a ProcEntry> {
    let q = query.trim().to_lowercase();
    let mut hits: Vec<&ProcEntry> = all
        .iter()
        .filter(|e| q.is_empty() || e.proc.name.to_lowercase().contains(&q))
        .collect();
    if sort == "mem" {
        hits.sort_by_key(|e| std::cmp::Reverse(e.proc.mem));
    } else {
        hits.sort_by(|a, b| b.proc.cpu.total_cmp(&a.proc.cpu));
    }
    hits.truncate(limit);
    hits
}

fn user_name(uid: u32) -> Option<String> {
    static USERS: OnceLock<Mutex<(Option<Users>, Option<Instant>)>> = OnceLock::new();
    let mut cache = USERS.get_or_init(Default::default).lock().ok()?;
    let find = |u: &Users| {
        u.iter()
            .find(|x| **x.id() == uid)
            .map(|x| x.name().to_string())
    };
    if let Some(name) = cache.0.as_ref().and_then(find) {
        return Some(name);
    }
    // Unknown uid: re-read the user list, at most once a minute.
    if cache
        .1
        .is_none_or(|t| t.elapsed() > Duration::from_secs(60))
    {
        cache.0 = Users::new_with_refreshed_list().ok();
        cache.1 = Some(Instant::now());
    }
    cache.0.as_ref().and_then(find)
}

/// Processes matching the filter, from the latest sample (all of them, not just the top 8).
#[tauri::command]
pub fn find_processes(query: String, sort: Option<String>) -> Vec<ProcMatch> {
    let all = all_procs().lock().unwrap();
    filter_procs(&all, &query, sort.as_deref().unwrap_or("cpu"), MATCH_LIMIT)
        .into_iter()
        .map(|e| ProcMatch {
            pid: e.proc.pid,
            name: e.proc.name.clone(),
            cpu: e.proc.cpu,
            mem: e.proc.mem,
            mem_pct: e.proc.mem_pct,
            user: e.uid.and_then(user_name),
        })
        .collect()
}

/// Why a pid may not be signalled, before trying.
fn kill_guard(pid: u32, own: u32) -> Result<i32, String> {
    if pid <= 1 {
        return Err("neoDEX won't signal the system's launchd or kernel".into());
    }
    if pid == own {
        return Err("That's neoDEX itself; quit it from its menu instead".into());
    }
    i32::try_from(pid).map_err(|_| "That isn't a valid process ID".to_string())
}

fn kill_error(errno: i32) -> String {
    match errno {
        libc::EPERM => "That process belongs to another user".into(),
        libc::ESRCH => "That process has already exited".into(),
        e => format!(
            "Couldn't signal the process: {}",
            std::io::Error::from_raw_os_error(e)
        ),
    }
}

/// Quit (SIGTERM) or force quit (SIGKILL) a process.
#[tauri::command]
pub fn kill_process(pid: u32, force: bool) -> Result<(), String> {
    let pid = kill_guard(pid, std::process::id())?;
    let sig = if force { libc::SIGKILL } else { libc::SIGTERM };
    // SAFETY: kill(2) takes plain integers and touches no memory of ours.
    if unsafe { libc::kill(pid, sig) } == 0 {
        Ok(())
    } else {
        Err(kill_error(
            std::io::Error::last_os_error().raw_os_error().unwrap_or(0),
        ))
    }
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot {
    cpu_freq_min: u64,
    cpu_freq_max: u64,
    temp_c: Option<f32>,
    power: crate::power::Power,
    cpu_total: f32,
    cpu_cores: Vec<f32>,
    mem_used: u64,
    mem_total: u64,
    swap_used: u64,
    swap_total: u64,
    load: [f64; 3],
    uptime: u64,
    process_count: usize,
    /// Busiest by CPU.
    top: Vec<Proc>,
    /// Largest by resident memory.
    top_mem: Vec<Proc>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SystemInfo {
    os: String,
    os_version: String,
    hostname: String,
    manufacturer: String,
    model: String,
    chassis: String,
    cpu_brand: String,
    cores: usize,
    /// Apple Silicon performance / efficiency core counts.
    perf_cores: Option<u32>,
    eff_cores: Option<u32>,
}

fn sysctl(key: &str) -> Option<String> {
    let out = std::process::Command::new("sysctl")
        .args(["-n", key])
        .output()
        .ok()?;
    Some(String::from_utf8_lossy(&out.stdout).trim().to_string()).filter(|s| !s.is_empty())
}

/// Static machine facts, fetched once by the UI. Spawns sysctl/pmset, so off the main thread.
#[tauri::command(async)]
pub fn system_info() -> SystemInfo {
    let model = sysctl("hw.model").unwrap_or_default();
    let chassis = if model.contains("MacBook") || crate::power::read().battery.is_some() {
        "Laptop"
    } else {
        "Desktop"
    };
    let mut sys = System::new().ok();
    if let Some(s) = sys.as_mut() {
        s.refresh_cpu_all();
    }
    SystemInfo {
        os: System::name().unwrap_or_else(|_| "macOS".into()),
        os_version: System::os_version().unwrap_or_default(),
        hostname: System::host_name().unwrap_or_default(),
        manufacturer: "Apple".into(),
        model,
        chassis: chassis.into(),
        cpu_brand: sysctl("machdep.cpu.brand_string").unwrap_or_default(),
        cores: sys.as_ref().map(|s| s.cpus().len()).unwrap_or(0),
        perf_cores: sysctl("hw.perflevel0.physicalcpu").and_then(|v| v.parse().ok()),
        eff_cores: sysctl("hw.perflevel1.physicalcpu").and_then(|v| v.parse().ok()),
    }
}

pub fn spawn_sampler(app: AppHandle) {
    std::thread::Builder::new()
        .name("stats".into())
        .spawn(move || {
            let mut sys = match System::new() {
                Ok(sys) => sys,
                Err(e) => {
                    eprintln!("stats disabled: {e}");
                    return;
                }
            };
            let procs = ProcessRefreshKind::nothing().with_cpu().with_memory();
            let mut components = Components::new_with_refreshed_list().ok();
            let mut tick = 0u32;
            let mut power = crate::power::Power::default();
            loop {
                // Battery details spawn ioreg/pmset: every 5th sample (10–25 s) is plenty.
                if tick.is_multiple_of(5) {
                    power = crate::power::read();
                }
                tick = tick.wrapping_add(1);
                if let Some(c) = components.as_mut() {
                    c.refresh(false);
                }
                let temp_c = components.as_ref().and_then(|c| {
                    c.iter()
                        .filter_map(|c| c.temperature())
                        .filter(|t| *t > 0.0)
                        .reduce(f32::max)
                });
                sys.refresh_cpu_usage();
                sys.refresh_memory();
                sys.refresh_processes_specifics(ProcessesToUpdate::All, true, procs);

                let all: Vec<ProcEntry> = sys
                    .processes()
                    .values()
                    .map(|p| ProcEntry {
                        proc: Proc {
                            pid: p.pid().as_u32(),
                            name: p.name().to_string_lossy().into_owned(),
                            cpu: p.cpu_usage(),
                            mem: p.memory(),
                            mem_pct: 100.0 * p.memory() as f32 / sys.total_memory().max(1) as f32,
                        },
                        uid: p.user_id().map(|u| **u),
                    })
                    .collect();
                let process_count = all.len();
                let pick = |sort| -> Vec<Proc> {
                    filter_procs(&all, "", sort, TOP_PROCESSES)
                        .into_iter()
                        .map(|e| e.proc.clone())
                        .collect()
                };
                let (top, top_mem) = (pick("cpu"), pick("mem"));
                *all_procs().lock().unwrap() = all;

                let load = System::load_average()
                    .map(|l| [l.one, l.five, l.fifteen])
                    .unwrap_or_default();
                let freqs = sys.cpus().iter().map(|c| c.frequency());
                let snap = Snapshot {
                    cpu_freq_min: freqs.clone().min().unwrap_or(0),
                    cpu_freq_max: freqs.max().unwrap_or(0),
                    temp_c,
                    power: power.clone(),
                    cpu_total: sys.global_cpu_usage(),
                    cpu_cores: sys.cpus().iter().map(|c| c.usage()).collect(),
                    mem_used: sys.used_memory(),
                    mem_total: sys.total_memory(),
                    swap_used: sys.used_swap(),
                    swap_total: sys.total_swap(),
                    load,
                    uptime: System::uptime().unwrap_or(0),
                    process_count,
                    top,
                    top_mem,
                };
                let _ = app.emit("stats", snap);
                pace(&app, sample_every);
            }
        })
        .expect("failed to start stats thread");
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(pid: u32, name: &str, cpu: f32, mem: u64) -> ProcEntry {
        ProcEntry {
            proc: Proc {
                pid,
                name: name.into(),
                cpu,
                mem,
                mem_pct: 0.0,
            },
            uid: None,
        }
    }

    #[test]
    fn filter_matches_name_case_insensitively_and_sorts() {
        let all = [
            entry(10, "Safari", 5.0, 900),
            entry(11, "com.apple.WebKit.WebContent", 20.0, 300),
            entry(12, "Safari Networking", 1.0, 100),
            entry(13, "node", 50.0, 5000),
        ];
        let pids = |v: Vec<&ProcEntry>| v.iter().map(|e| e.proc.pid).collect::<Vec<_>>();
        assert_eq!(pids(filter_procs(&all, " SAF ", "cpu", 30)), [10, 12]);
        assert_eq!(pids(filter_procs(&all, "", "cpu", 2)), [13, 11]);
        assert_eq!(pids(filter_procs(&all, "", "mem", 2)), [13, 10]);
        assert_eq!(pids(filter_procs(&all, "webkit", "mem", 30)), [11]);
        assert!(filter_procs(&all, "nothing", "cpu", 30).is_empty());
    }

    #[test]
    fn kill_guard_refuses_system_and_self() {
        assert!(kill_guard(0, 500).is_err());
        assert!(kill_guard(1, 500).is_err());
        assert!(kill_guard(500, 500).unwrap_err().contains("neoDEX itself"));
        assert!(kill_guard(u32::MAX, 500).is_err());
        assert_eq!(kill_guard(4242, 500), Ok(4242));
    }

    #[test]
    fn kill_errors_are_plain() {
        assert_eq!(
            kill_error(libc::EPERM),
            "That process belongs to another user"
        );
        assert_eq!(kill_error(libc::ESRCH), "That process has already exited");
    }

    #[test]
    fn kill_process_refuses_before_signalling() {
        assert!(kill_process(1, true).is_err());
        assert!(kill_process(std::process::id(), false).is_err());
    }

    /// Signals only a `sleep` this test starts itself.
    #[test]
    fn kill_process_quits_and_force_quits_own_child() {
        use std::os::unix::process::ExitStatusExt;
        for (force, sig) in [(false, libc::SIGTERM), (true, libc::SIGKILL)] {
            let mut child = std::process::Command::new("/bin/sleep")
                .arg("300")
                .spawn()
                .unwrap();
            let pid = child.id();
            assert_eq!(kill_process(pid, force), Ok(()));
            assert_eq!(child.wait().unwrap().signal(), Some(sig));
            // Reaped, so the pid is gone.
            assert_eq!(
                kill_process(pid, force).unwrap_err(),
                "That process has already exited"
            );
        }
    }
}

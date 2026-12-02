//! CPU, memory and process stats read in-process via sysinfo and pushed to the UI.
//! Samples every 2 s while the window is focused, every 5 s otherwise.

use std::time::Duration;

use serde::Serialize;
use sysinfo::{Components, ProcessRefreshKind, ProcessesToUpdate, System};
use tauri::{AppHandle, Emitter, Manager};

const TOP_PROCESSES: usize = 8;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Proc {
    pid: u32,
    name: String,
    cpu: f32,
    mem: u64,
    mem_pct: f32,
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
    top: Vec<Proc>,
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

                let mut top: Vec<Proc> = sys
                    .processes()
                    .values()
                    .map(|p| Proc {
                        pid: p.pid().as_u32(),
                        name: p.name().to_string_lossy().into_owned(),
                        cpu: p.cpu_usage(),
                        mem: p.memory(),
                        mem_pct: 100.0 * p.memory() as f32 / sys.total_memory().max(1) as f32,
                    })
                    .collect();
                top.sort_by(|a, b| b.cpu.total_cmp(&a.cpu));
                let process_count = top.len();
                top.truncate(TOP_PROCESSES);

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
                };
                let _ = app.emit("stats", snap);

                let focused = app
                    .get_webview_window("main")
                    .and_then(|w| w.is_focused().ok())
                    .unwrap_or(true);
                std::thread::sleep(Duration::from_secs(if focused { 2 } else { 5 }));
            }
        })
        .expect("failed to start stats thread");
}

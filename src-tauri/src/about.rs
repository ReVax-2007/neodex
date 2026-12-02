//! neofetch-style facts about this Mac for the About panel. They don't change while the
//! app runs, so they're read once (`system_profiler` takes about a second).

use std::process::Command;

use serde::Serialize;

#[derive(Clone, Serialize, Default, Debug)]
#[serde(rename_all = "camelCase")]
pub struct About {
    pub user: String,
    pub host: String,
    /// "macOS 26.5.1 Tahoe (25F80)"
    pub os: String,
    pub kernel: String,
    /// "MacBook Pro (Mac17,2)"
    pub model: String,
    /// "Apple M5 · 10 cores (4 Super, 6 Efficiency)"
    pub chip: String,
    /// "Apple M5 · 10 cores · Metal 4"
    pub gpu: String,
    pub memory: String,
    /// Built-in and external displays: "Color LCD 3024×1964 Retina".
    pub displays: Vec<String>,
    /// "zsh 5.9"
    pub shell: String,
    /// "135 (brew), 5 (cask), 8 (cargo)"
    pub packages: String,
    pub version: String,
}

fn run(cmd: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(cmd).args(args).output().ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).trim().to_string())
}

#[tauri::command]
pub async fn about() -> About {
    tauri::async_runtime::spawn_blocking(read)
        .await
        .unwrap_or_default()
}

fn read() -> About {
    let profile = run(
        "/usr/sbin/system_profiler",
        &["SPHardwareDataType", "SPDisplaysDataType"],
    )
    .unwrap_or_default();
    let (hw, gfx) = profile
        .split_once("Graphics/Displays:")
        .unwrap_or((&profile, ""));
    let mut about = parse_profile(hw, gfx);

    about.user = std::env::var("USER").unwrap_or_default();
    about.host = sysinfo::System::host_name()
        .unwrap_or_default()
        .trim_end_matches(".local")
        .to_string();
    let ver = run("/usr/bin/sw_vers", &["-productVersion"]).unwrap_or_default();
    let build = run("/usr/bin/sw_vers", &["-buildVersion"]).unwrap_or_default();
    about.os = format!("macOS {ver} {} ({build})", codename(&ver))
        .replace("  ", " ")
        .replace(" ()", "");
    about.kernel = format!(
        "Darwin {}",
        sysinfo::System::kernel_version().unwrap_or_default()
    );
    // The same shell neoDEX's panes run (pty.rs).
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
    about.shell = run(&shell, &["--version"])
        .and_then(|v| {
            let mut w = v.split_whitespace();
            Some(format!("{} {}", w.next()?, w.next()?))
        })
        .unwrap_or_else(|| shell.rsplit('/').next().unwrap_or("").to_string());
    about.packages = packages();
    about.version = env!("CARGO_PKG_VERSION").into();
    about
}

fn codename(version: &str) -> &'static str {
    match version.split('.').next().and_then(|m| m.parse::<u32>().ok()) {
        Some(26) => "Tahoe",
        Some(15) => "Sequoia",
        Some(14) => "Sonoma",
        Some(13) => "Ventura",
        Some(12) => "Monterey",
        Some(11) => "Big Sur",
        _ => "",
    }
}

/// `Key: value` from an indented system_profiler section.
fn value<'a>(text: &'a str, key: &str) -> Option<&'a str> {
    text.lines()
        .find_map(|l| l.trim().strip_prefix(key)?.strip_prefix(": "))
}

fn parse_profile(hw: &str, gfx: &str) -> About {
    let mut a = About::default();
    let name = value(hw, "Model Name").unwrap_or("Mac");
    a.model = match value(hw, "Model Identifier") {
        Some(id) => format!("{name} ({id})"),
        None => name.into(),
    };
    let chip = value(hw, "Chip")
        .or_else(|| value(hw, "Processor Name"))
        .unwrap_or("");
    a.chip = match value(hw, "Total Number of Cores") {
        // "10 (4 Super and 6 Efficiency)" -> "10 cores (4 Super, 6 Efficiency)"
        Some(c) => format!(
            "{chip} · {}",
            c.replacen(' ', " cores ", 1).replace(" and ", ", ")
        ),
        None => chip.into(),
    };
    a.memory = value(hw, "Memory").unwrap_or("").into();

    // The GPU part comes before "Displays:"; each display is a "Name:" line followed by details.
    let (card, screens) = gfx.split_once("Displays:").unwrap_or((gfx, ""));
    let mut gpu = vec![value(card, "Chipset Model").unwrap_or("").to_string()];
    if let Some(c) = value(card, "Total Number of Cores") {
        gpu.push(format!("{c} cores"));
    }
    if let Some(m) = value(card, "Metal Support") {
        gpu.push(m.into());
    }
    a.gpu = gpu
        .into_iter()
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join(" · ");

    let mut current: Option<String> = None;
    for line in screens.lines() {
        let t = line.trim();
        if t.ends_with(':') && !t.contains(": ") {
            current = Some(t.trim_end_matches(':').to_string());
        } else if let (Some(n), Some(res)) = (&current, t.strip_prefix("Resolution: ")) {
            a.displays
                .push(format!("{n} {}", res.replacen(" x ", "×", 1)));
            current = None;
        }
    }
    a
}

/// Installed package counts: Homebrew formulae and casks, `cargo install` crates.
fn packages() -> String {
    let count = |dir: &str| {
        std::fs::read_dir(dir).map(|d| {
            d.filter_map(Result::ok)
                .filter(|e| !e.file_name().to_string_lossy().starts_with('.'))
                .count()
        })
    };
    let mut parts = Vec::new();
    for prefix in ["/opt/homebrew", "/usr/local"] {
        if let Ok(n) = count(&format!("{prefix}/Cellar")) {
            parts.push(format!("{n} (brew)"));
            if let Ok(c) = count(&format!("{prefix}/Caskroom")) {
                parts.push(format!("{c} (cask)"));
            }
            break;
        }
    }
    let home = std::env::var("HOME").unwrap_or_default();
    let cargo = std::fs::read_to_string(format!("{home}/.cargo/.crates2.json"))
        .ok()
        .and_then(|t| serde_json::from_str::<serde_json::Value>(&t).ok())
        .and_then(|v| v.get("installs")?.as_object().map(|o| o.len()));
    if let Some(n) = cargo {
        parts.push(format!("{n} (cargo)"));
    }
    parts.join(", ")
}

#[cfg(test)]
mod tests {
    use super::*;

    const HW: &str = "Hardware:\n\n    Hardware Overview:\n\n      Model Name: MacBook Pro\n      Model Identifier: Mac17,2\n      Chip: Apple M5\n      Total Number of Cores: 10 (4 Super and 6 Efficiency)\n      Memory: 16 GB\n";
    const GFX: &str = "\n\n    Apple M5:\n\n      Chipset Model: Apple M5\n      Type: GPU\n      Total Number of Cores: 10\n      Metal Support: Metal 4\n      Displays:\n        Color LCD:\n          Display Type: Built-in Liquid Retina XDR Display\n          Resolution: 3024 x 1964 Retina\n          Main Display: Yes\n        LG HDR 4K:\n          Resolution: 3840 x 2160 (2160p/4K UHD 1 - Ultra High Definition)\n";

    #[test]
    fn profile() {
        let a = parse_profile(HW, GFX);
        assert_eq!(a.model, "MacBook Pro (Mac17,2)");
        assert_eq!(a.chip, "Apple M5 · 10 cores (4 Super, 6 Efficiency)");
        assert_eq!(a.gpu, "Apple M5 · 10 cores · Metal 4");
        assert_eq!(a.memory, "16 GB");
        assert_eq!(
            a.displays,
            vec![
                "Color LCD 3024×1964 Retina",
                "LG HDR 4K 3840×2160 (2160p/4K UHD 1 - Ultra High Definition)"
            ]
        );
    }

    #[test]
    #[ignore]
    fn this_mac() {
        println!("{:#?}", read());
    }
}

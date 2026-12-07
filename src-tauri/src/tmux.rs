//! tmux sessions on this Mac, for "attach" in the command palette.

use std::path::PathBuf;
use std::process::Command;

use serde::Serialize;

#[derive(Serialize, Debug, PartialEq)]
pub struct TmuxSession {
    pub name: String,
    pub windows: u32,
    pub attached: bool,
}

/// tmux, wherever Homebrew or the system put it (an app opened from Finder has a short PATH).
fn tmux() -> Option<PathBuf> {
    let from_path = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).map(|d| d.join("tmux")).collect::<Vec<_>>())
        .unwrap_or_default();
    ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        .into_iter()
        .map(PathBuf::from)
        .chain(from_path)
        .find(|p| p.is_file())
}

fn parse(out: &str) -> Vec<TmuxSession> {
    out.lines()
        .filter_map(|l| {
            let mut f = l.split('\t');
            let name = f.next()?.to_string();
            let windows = f.next()?.parse().ok()?;
            let attached = f.next()?.parse::<u32>().ok()? > 0;
            (!name.is_empty()).then_some(TmuxSession { name, windows, attached })
        })
        .collect()
}

/// Running tmux sessions (none when tmux isn't installed or no server is running).
#[tauri::command]
pub fn tmux_sessions() -> Vec<TmuxSession> {
    let Some(bin) = tmux() else { return Vec::new() };
    Command::new(bin)
        .args(["list-sessions", "-F", "#{session_name}\t#{session_windows}\t#{session_attached}"])
        .output()
        .ok()
        .filter(|o| o.status.success())
        .map(|o| parse(&String::from_utf8_lossy(&o.stdout)))
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_list_sessions() {
        let s = parse("work\t3\t1\nmy notes\t1\t0\nbroken line\n");
        assert_eq!(s, vec![
            TmuxSession { name: "work".into(), windows: 3, attached: true },
            TmuxSession { name: "my notes".into(), windows: 1, attached: false },
        ]);
    }
}

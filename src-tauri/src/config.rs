//! `~/.config/neodex/config.toml`: theme, terminal font and hidden panels, reloaded live,
//! plus the folders neoDEX reads extra themes from (Ghostty's, yours, and neoDEX's own).

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter};

/// Panels that `hide-panels` can name.
pub const PANELS: [&str; 7] = ["battery", "processes", "network", "commands", "tasks", "claude", "this-mac"];

const TEMPLATE: &str = r##"# neoDEX settings. Saved changes apply within a couple of seconds.
# Remove the leading "# " from a line to use it.

# A built-in theme id (tron, dracula, nord, catppuccin-mocha, tokyo-night, gruvbox-dark,
# one-dark, solarized-dark, rose-pine, monokai-pro, iterm2, catppuccin-latte, solarized-light,
# github-light, gruvbox-light, amber, ghost, phosphor, crimson, synth, paper), or any Ghostty
# theme by name ("ghostty:Kanagawa Wave"), or a file in ~/.config/neodex/themes
# ("file:Mine.itermcolors" or "file:mine.conf" in Ghostty's format).
# theme = "dracula"

# Terminal font. ⌘+ / ⌘- / ⌘0 change the size for this session.
# font-family = "JetBrains Mono"
# font-size = 13

# Panels to hide: battery, processes, network, commands, tasks, claude, this-mac
# hide-panels = ["battery"]
"##;

#[derive(Deserialize, Serialize, Default, Clone, Debug, PartialEq)]
#[serde(default, rename_all(deserialize = "kebab-case", serialize = "camelCase"), deny_unknown_fields)]
pub struct Config {
    pub theme: Option<String>,
    pub font_family: Option<String>,
    pub font_size: Option<f32>,
    pub hide_panels: Vec<String>,
}

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ConfigState {
    pub path: String,
    pub exists: bool,
    pub config: Config,
    /// Why the file couldn't be used; the defaults apply meanwhile.
    pub error: Option<String>,
}

fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_default()
}

pub fn dir() -> PathBuf {
    home().join(".config/neodex")
}

fn path() -> PathBuf {
    dir().join("config.toml")
}

/// Parse and check a config file's text.
pub fn parse(text: &str) -> Result<Config, String> {
    let c: Config = toml::from_str(text).map_err(|e| e.message().to_string())?;
    if let Some(s) = c.font_size {
        if !(8.0..=32.0).contains(&s) {
            return Err(format!("font-size must be between 8 and 32, not {s}"));
        }
    }
    if let Some(p) = c.hide_panels.iter().find(|p| !PANELS.contains(&p.as_str())) {
        return Err(format!(
            "hide-panels: unknown panel \"{p}\" (use {})",
            PANELS.join(", ")
        ));
    }
    Ok(c)
}

fn read() -> ConfigState {
    let p = path();
    let (exists, config, error) = match std::fs::read_to_string(&p) {
        Ok(text) => match parse(&text) {
            Ok(c) => (true, c, None),
            Err(e) => (true, Config::default(), Some(e)),
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (false, Config::default(), None),
        Err(e) => (true, Config::default(), Some(e.to_string())),
    };
    ConfigState {
        path: p.to_string_lossy().into_owned(),
        exists,
        config,
        error,
    }
}

#[tauri::command]
pub fn config_get() -> ConfigState {
    read()
}

/// Create the file from the commented template if it doesn't exist; returns its path.
#[tauri::command]
pub fn config_create() -> Result<String, String> {
    let p = path();
    if !p.exists() {
        std::fs::create_dir_all(dir()).map_err(|e| e.to_string())?;
        std::fs::write(&p, TEMPLATE).map_err(|e| e.to_string())?;
    }
    Ok(p.to_string_lossy().into_owned())
}

/// Emit `config-changed` whenever the file is created, edited or removed.
pub fn spawn_watcher(app: AppHandle) {
    std::thread::spawn(move || {
        let stamp = || std::fs::metadata(path()).and_then(|m| m.modified()).ok();
        let mut last: Option<SystemTime> = stamp();
        loop {
            std::thread::sleep(Duration::from_secs(2));
            let now = stamp();
            if now != last {
                last = now;
                let _ = app.emit("config-changed", read());
            }
        }
    });
}

// ── Extra themes ────────────────────────────────────────────────────────────────────

#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct ThemeFile {
    /// "ghostty" (themes shipped with Ghostty or in ~/.config/ghostty/themes) or "file"
    /// (~/.config/neodex/themes).
    pub source: &'static str,
    pub name: String,
}

fn theme_dirs() -> [(&'static str, PathBuf); 3] {
    [
        (
            "ghostty",
            PathBuf::from("/Applications/Ghostty.app/Contents/Resources/ghostty/themes"),
        ),
        ("ghostty", home().join(".config/ghostty/themes")),
        ("file", dir().join("themes")),
    ]
}

fn list_dir(source: &'static str, dir: &Path) -> Vec<ThemeFile> {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    entries
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_file() || t.is_symlink()))
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| !n.starts_with('.'))
        .map(|name| ThemeFile { source, name })
        .collect()
}

/// Every theme file neoDEX can load. A theme in ~/.config/ghostty/themes replaces Ghostty's
/// own of the same name, as it does in Ghostty.
#[tauri::command]
pub fn theme_files() -> Vec<ThemeFile> {
    let mut out: Vec<ThemeFile> = Vec::new();
    for (source, d) in theme_dirs() {
        for f in list_dir(source, &d) {
            out.retain(|o| o != &f);
            out.push(f);
        }
    }
    out.sort_by(|a, b| (a.source, a.name.to_lowercase()).cmp(&(b.source, b.name.to_lowercase())));
    out
}

/// A theme file's text, by source and bare file name (no paths), from the folders above.
#[tauri::command]
pub fn theme_file(source: String, name: String) -> Result<String, String> {
    if name.is_empty() || name.contains('/') || name.starts_with('.') {
        return Err("not a theme name".into());
    }
    // Later folders win, as in theme_files.
    let found = theme_dirs()
        .into_iter()
        .rev()
        .filter(|(s, _)| *s == source)
        .map(|(_, d)| d.join(&name))
        .find(|p| p.is_file());
    let Some(p) = found else {
        return Err(format!("no {source} theme named \"{name}\""));
    };
    let meta = std::fs::metadata(&p).map_err(|e| e.to_string())?;
    if meta.len() > 256 * 1024 {
        return Err("that theme file is too large".into());
    }
    std::fs::read_to_string(&p).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn template_is_valid_and_empty() {
        assert_eq!(parse(TEMPLATE).unwrap(), Config::default());
    }

    #[test]
    fn parses_settings() {
        let c = parse(
            "theme = \"ghostty:Kanagawa Wave\"\nfont-family = \"JetBrains Mono\"\nfont-size = 14\nhide-panels = [\"battery\", \"this-mac\"]\n",
        )
        .unwrap();
        assert_eq!(c.theme.as_deref(), Some("ghostty:Kanagawa Wave"));
        assert_eq!(c.font_size, Some(14.0));
        assert_eq!(c.hide_panels, vec!["battery", "this-mac"]);
    }

    #[test]
    fn rejects_bad_values() {
        assert!(parse("font-size = 3").unwrap_err().contains("between 8 and 32"));
        assert!(parse("hide-panels = [\"clock\"]").unwrap_err().contains("unknown panel"));
        assert!(parse("colour = \"red\"").is_err()); // unknown key: likely a typo
        assert!(parse("theme = ").is_err());
    }

    #[test]
    fn theme_names_cannot_escape_the_folders() {
        for bad in ["../config.toml", "a/b", ".hidden", ""] {
            assert!(theme_file("file".into(), bad.into()).is_err(), "{bad}");
        }
    }
}

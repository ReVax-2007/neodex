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

# Cursor: "block", "bar" or "underline", and whether it blinks.
# cursor-style = "block"
# cursor-blink = true

# Lines of scrollback each pane keeps (1000 to 100000).
# scrollback-lines = 10000

# Copy selected text to the clipboard as soon as you select it.
# copy-on-select = false

# Use ⌥ as Meta/Alt (⌥B, ⌥F… for word jumps). Set false to type ⌥ characters such as € or #.
# option-as-alt = true

# Ask before pasting several lines into a shell that would run each line straight away.
# paste-protection = true

# A system-wide shortcut that shows or hides neoDEX from any app, for example "Ctrl+`",
# "Alt+Space" or "CmdOrCtrl+Shift+Space".
# toggle-hotkey = "Ctrl+`"

# macOS notifications when a long command finishes or a program asks for attention while
# neoDEX is in the background.
# notifications = true

# See-through window: 0.3 to 1 (opaque), with the desktop blurred behind it.
# background-opacity = 0.9
# background-blur = true

# Ligatures (=>, !=, ->…) in fonts that have them, such as JetBrains Mono or Fira Code.
# font-ligatures = false

# Shortcuts: a shortcut = an action, "none" to free it for the shell, or "text:…" to type.
# Actions are listed in docs/configuration.md.
# [keybindings]
# "Cmd+Shift+E" = "split-right"
# "Cmd+Left" = "text:\u0001"

# Profiles: a theme and tab colour for panes where you ssh to a host, or work in a folder.
# [[profiles]]
# name = "production"
# host = "prod-*"
# theme = "crimson"
# tab-color = "#ff3355"
"##;

#[derive(Deserialize, Serialize, Default, Clone, Debug, PartialEq)]
#[serde(default, rename_all(deserialize = "kebab-case", serialize = "camelCase"), deny_unknown_fields)]
pub struct Config {
    pub theme: Option<String>,
    pub font_family: Option<String>,
    pub font_size: Option<f32>,
    pub hide_panels: Vec<String>,
    pub cursor_style: Option<String>,
    pub cursor_blink: Option<bool>,
    pub scrollback_lines: Option<u32>,
    pub copy_on_select: Option<bool>,
    pub option_as_alt: Option<bool>,
    pub paste_protection: Option<bool>,
    pub toggle_hotkey: Option<String>,
    pub notifications: Option<bool>,
    pub background_opacity: Option<f32>,
    pub background_blur: Option<bool>,
    pub font_ligatures: Option<bool>,
    pub keybindings: std::collections::BTreeMap<String, String>,
    pub profiles: Vec<Profile>,
}

/// Settings for panes whose ssh host or folder matches (`[[profiles]]`).
#[derive(Deserialize, Serialize, Default, Clone, Debug, PartialEq)]
#[serde(default, rename_all(deserialize = "kebab-case", serialize = "camelCase"), deny_unknown_fields)]
pub struct Profile {
    pub name: Option<String>,
    /// Glob on the host you ssh to (`prod-*`, `*.example.com`).
    pub host: Option<String>,
    /// Glob on the pane's folder (`~/work/client/*`).
    pub dir: Option<String>,
    pub theme: Option<String>,
    /// `#rrggbb`: the tab's colour while the profile applies.
    pub tab_color: Option<String>,
}

pub const CURSOR_STYLES: [&str; 3] = ["block", "bar", "underline"];

#[derive(Serialize, Clone, Debug)]
#[serde(rename_all = "camelCase")]
pub struct ConfigState {
    pub path: String,
    pub exists: bool,
    pub config: Config,
    /// Why the file couldn't be used; the defaults apply meanwhile.
    pub error: Option<String>,
    /// Every shortcut in effect: the defaults with `[keybindings]` applied.
    pub bindings: Vec<crate::keys::Binding>,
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
    if let Some(st) = c.cursor_style.as_deref().filter(|s| !CURSOR_STYLES.contains(s)) {
        return Err(format!("cursor-style: \"{st}\" isn't one of {}", CURSOR_STYLES.join(", ")));
    }
    if let Some(n) = c.scrollback_lines.filter(|n| !(1000..=100_000).contains(n)) {
        return Err(format!("scrollback-lines must be between 1000 and 100000, not {n}"));
    }
    if let Some(o) = c.background_opacity.filter(|o| !(0.3..=1.0).contains(o)) {
        return Err(format!("background-opacity must be between 0.3 and 1, not {o}"));
    }
    for (keys, action) in &c.keybindings {
        crate::keys::check(keys, action)?;
    }
    for (i, p) in c.profiles.iter().enumerate() {
        let which = p.name.clone().unwrap_or_else(|| format!("profile {}", i + 1));
        if p.host.is_none() && p.dir.is_none() {
            return Err(format!("profiles: {which} needs host or dir to say where it applies"));
        }
        if let Some(col) = p.tab_color.as_deref().filter(|c| !is_hex_color(c)) {
            return Err(format!("profiles: {which}: tab-color must look like \"#ff3355\", not \"{col}\""));
        }
    }
    if let Some(k) = &c.toggle_hotkey {
        k.parse::<tauri_plugin_global_shortcut::Shortcut>()
            .map_err(|e| format!("toggle-hotkey: \"{k}\" isn't a shortcut neoDEX understands ({e})"))?;
    }
    Ok(c)
}

fn is_hex_color(c: &str) -> bool {
    c.len() == 7 && c.starts_with('#') && c[1..].chars().all(|ch| ch.is_ascii_hexdigit())
}

pub fn read() -> ConfigState {
    let p = path();
    let (exists, config, error) = match std::fs::read_to_string(&p) {
        Ok(text) => match parse(&text) {
            Ok(c) => (true, c, None),
            Err(e) => (true, Config::default(), Some(e)),
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (false, Config::default(), None),
        Err(e) => (true, Config::default(), Some(e.to_string())),
    };
    let bindings = crate::keys::effective(&config.keybindings);
    ConfigState {
        path: p.to_string_lossy().into_owned(),
        exists,
        config,
        error,
        bindings,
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

/// Emit `config-changed` whenever the file is created, edited or removed, and keep the
/// toggle hotkey in step with it.
pub fn spawn_watcher(app: AppHandle) {
    let first = read();
    set_hotkey(&app, first.config.toggle_hotkey.as_deref());
    crate::config_changed(&app, &first);
    std::thread::spawn(move || {
        let stamp = || std::fs::metadata(path()).and_then(|m| m.modified()).ok();
        let mut last: Option<SystemTime> = stamp();
        loop {
            std::thread::sleep(Duration::from_secs(2));
            let now = stamp();
            if now != last {
                last = now;
                let state = read();
                // A file with an error keeps the hotkey that was working.
                if state.error.is_none() {
                    set_hotkey(&app, state.config.toggle_hotkey.as_deref());
                }
                crate::config_changed(&app, &state);
                let _ = app.emit("config-changed", state);
            }
        }
    });
}

// ── Toggle hotkey ───────────────────────────────────────────────────────────────────

/// The registered `toggle-hotkey`, as written in the file.
static HOTKEY: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

fn set_hotkey(app: &AppHandle, key: Option<&str>) {
    use tauri_plugin_global_shortcut::GlobalShortcutExt;
    let mut current = HOTKEY.lock().unwrap();
    if current.as_deref() == key {
        return;
    }
    let gs = app.global_shortcut();
    if let Some(old) = current.take() {
        let _ = gs.unregister(old.as_str());
    }
    if let Some(k) = key {
        match gs.register(k) {
            Ok(()) => *current = Some(k.to_string()),
            // Usually another app owns the shortcut.
            Err(e) => {
                let _ = app.emit("config-notice", format!("toggle-hotkey \"{k}\" couldn't be registered: {e}"));
            }
        }
    }
}

/// The hotkey's action: bring neoDEX to the front, or hide it when it already is.
pub fn toggle_window(app: &AppHandle) {
    let Some(w) = crate::windows::current(app) else { return };
    let front = w.is_visible().unwrap_or(false)
        && !w.is_minimized().unwrap_or(false)
        && w.is_focused().unwrap_or(false);
    if front {
        #[cfg(target_os = "macos")]
        let _ = app.hide(); // hands focus back to the app you were in
        #[cfg(not(target_os = "macos"))]
        let _ = w.hide();
    } else {
        #[cfg(target_os = "macos")]
        let _ = app.show();
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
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
        let c = parse(
            "cursor-style = \"bar\"\ncursor-blink = false\nscrollback-lines = 50000\ncopy-on-select = true\noption-as-alt = false\npaste-protection = false\ntoggle-hotkey = \"Ctrl+`\"\n",
        )
        .unwrap();
        assert_eq!(c.cursor_style.as_deref(), Some("bar"));
        assert_eq!(c.scrollback_lines, Some(50_000));
        assert_eq!(c.option_as_alt, Some(false));
        assert_eq!(c.toggle_hotkey.as_deref(), Some("Ctrl+`"));
        let c = parse(
            "background-opacity = 0.85\nbackground-blur = true\nfont-ligatures = true\n[keybindings]\n\"Cmd+Shift+E\" = \"split-right\"\n[[profiles]]\nname = \"prod\"\nhost = \"prod-*\"\ntheme = \"crimson\"\ntab-color = \"#ff3355\"\n",
        )
        .unwrap();
        assert_eq!(c.background_opacity, Some(0.85));
        assert_eq!(c.keybindings.get("Cmd+Shift+E").map(String::as_str), Some("split-right"));
        assert_eq!(c.profiles[0].host.as_deref(), Some("prod-*"));
        assert_eq!(c.profiles[0].tab_color.as_deref(), Some("#ff3355"));
    }

    #[test]
    fn rejects_bad_values() {
        assert!(parse("font-size = 3").unwrap_err().contains("between 8 and 32"));
        assert!(parse("hide-panels = [\"clock\"]").unwrap_err().contains("unknown panel"));
        assert!(parse("colour = \"red\"").is_err()); // unknown key: likely a typo
        assert!(parse("theme = ").is_err());
        assert!(parse("cursor-style = \"beam\"").unwrap_err().contains("cursor-style"));
        assert!(parse("scrollback-lines = 50").unwrap_err().contains("scrollback-lines"));
        assert!(parse("toggle-hotkey = \"Ctrl+Nope\"").unwrap_err().contains("toggle-hotkey"));
        assert!(parse("background-opacity = 0.1").unwrap_err().contains("background-opacity"));
        assert!(parse("[keybindings]\n\"Cmd+E\" = \"fly\"").unwrap_err().contains("isn't an action"));
        assert!(parse("[[profiles]]\ntheme = \"crimson\"").unwrap_err().contains("needs host or dir"));
        assert!(parse("[[profiles]]\nhost = \"x\"\ntab-color = \"red\"").unwrap_err().contains("tab-color"));
    }

    #[test]
    fn theme_names_cannot_escape_the_folders() {
        for bad in ["../config.toml", "a/b", ".hidden", ""] {
            assert!(theme_file("file".into(), bad.into()).is_err(), "{bad}");
        }
    }
}

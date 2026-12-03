//! Directory listing for the filesystem panel.
//! File commands run on the async pool (`command(async)`): plain sync commands run on the
//! main thread, so a slow volume or a huge folder would freeze the whole window.

use std::path::Path;
use std::time::UNIX_EPOCH;

use serde::Serialize;
use sysinfo::Disks;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Entry {
    name: String,
    path: String,
    is_dir: bool,
    is_symlink: bool,
    hidden: bool,
    size: u64,
    /// Milliseconds since the Unix epoch.
    modified: Option<u64>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Listing {
    path: String,
    parent: Option<String>,
    entries: Vec<Entry>,
    mount: Option<String>,
    mount_used_pct: Option<f64>,
}

#[tauri::command(async)]
pub fn list_dir(path: String) -> Result<Listing, String> {
    let dir = Path::new(&path);
    let mut entries: Vec<Entry> = std::fs::read_dir(dir)
        .map_err(|e| e.to_string())?
        .filter_map(Result::ok)
        .map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            let link = e.file_type().map(|t| t.is_symlink()).unwrap_or(false);
            // Follow symlinks so a link to a folder behaves like a folder.
            let meta = std::fs::metadata(e.path()).or_else(|_| e.metadata()).ok();
            Entry {
                hidden: name.starts_with('.'),
                path: e.path().to_string_lossy().into_owned(),
                is_dir: meta.as_ref().map(|m| m.is_dir()).unwrap_or(false),
                is_symlink: link,
                size: meta.as_ref().map(|m| m.len()).unwrap_or(0),
                modified: meta
                    .and_then(|m| m.modified().ok())
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_millis() as u64),
                name,
            }
        })
        .collect();
    entries.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });

    // Volume holding this directory: the disk with the longest matching mount point.
    let disks = Disks::new_with_refreshed_list().ok();
    let disk = disks.as_ref().and_then(|d| {
        d.iter()
            .filter(|d| dir.starts_with(d.mount_point()))
            .max_by_key(|d| d.mount_point().as_os_str().len())
    });

    Ok(Listing {
        path: dir.to_string_lossy().into_owned(),
        parent: dir.parent().map(|p| p.to_string_lossy().into_owned()),
        entries,
        mount: disk.map(|d| d.mount_point().to_string_lossy().into_owned()),
        mount_used_pct: disk.filter(|d| d.total_space() > 0).map(|d| {
            100.0 * (d.total_space() - d.available_space()) as f64 / d.total_space() as f64
        }),
    })
}

/// Open a file with its default macOS application, or a web link in the browser.
/// For each path: "file", "dir", or None when it doesn't exist. The terminal asks this to
/// decide which path-like words become ⌘-clickable links.
#[tauri::command(async)]
pub fn path_kinds(paths: Vec<String>) -> Vec<Option<&'static str>> {
    paths
        .iter()
        .take(200)
        .map(|p| match std::fs::metadata(p) {
            Ok(m) if m.is_dir() => Some("dir"),
            Ok(_) => Some("file"),
            Err(_) => None,
        })
        .collect()
}

#[tauri::command]
pub fn open_path(path: String) -> Result<(), String> {
    let is_web = path.starts_with("https://") || path.starts_with("http://");
    if !is_web && !Path::new(&path).exists() {
        return Err("no such file".into());
    }
    std::process::Command::new("open")
        .arg("--")
        .arg(&path)
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

const MAX_TEXT: u64 = 5 * 1024 * 1024;
const MAX_BINARY: u64 = 40 * 1024 * 1024;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TextFile {
    /// None when the file isn't text (contains NUL bytes or invalid UTF-8) or is too large.
    text: Option<String>,
    size: u64,
    too_large: bool,
}

/// Read a file for the in-app viewer/editor.
#[tauri::command(async)]
pub fn read_text_file(path: String) -> Result<TextFile, String> {
    let size = std::fs::metadata(&path).map_err(|e| e.to_string())?.len();
    if size > MAX_TEXT {
        return Ok(TextFile {
            text: None,
            size,
            too_large: true,
        });
    }
    let bytes = std::fs::read(&path).map_err(|e| e.to_string())?;
    let text = if bytes.contains(&0) {
        None
    } else {
        String::from_utf8(bytes).ok()
    };
    Ok(TextFile {
        text,
        size,
        too_large: false,
    })
}

/// Save from the in-app editor. Writes to a temp file and renames, so a failed
/// write can't leave a half-written file behind.
#[tauri::command(async)]
pub fn write_text_file(path: String, text: String) -> Result<(), String> {
    // Write through symlinks (e.g. dotfiles linked into a repo): renaming over the link
    // would replace it with a plain file and leave the real file unchanged.
    let resolved = std::fs::canonicalize(&path).unwrap_or_else(|_| path.clone().into());
    let target = resolved.as_path();
    let dir = target.parent().ok_or("invalid path")?;
    let name = target.file_name().ok_or("invalid path")?.to_string_lossy();
    let tmp = dir.join(format!(".{name}.neodex-tmp"));
    std::fs::write(&tmp, text.as_bytes()).map_err(|e| e.to_string())?;
    if let Ok(meta) = std::fs::metadata(target) {
        let _ = std::fs::set_permissions(&tmp, meta.permissions());
    }
    std::fs::rename(&tmp, target).map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        e.to_string()
    })
}

/// Raw bytes (images) for the viewer, sent without JSON encoding.
#[tauri::command(async)]
pub fn read_binary_file(path: String) -> Result<tauri::ipc::Response, String> {
    let size = std::fs::metadata(&path).map_err(|e| e.to_string())?.len();
    if size > MAX_BINARY {
        return Err("file too large to preview".into());
    }
    std::fs::read(&path)
        .map(tauri::ipc::Response::new)
        .map_err(|e| e.to_string())
}

/// An installed app that can open a folder (editors, IDEs, Git clients, terminals).
#[derive(Serialize)]
pub struct FolderApp {
    name: &'static str,
    path: String,
}

/// Apps known to open a folder as a project or window, by bundle name. Finder first.
const FOLDER_APPS: &[(&str, &str)] = &[
    ("Finder", "/System/Library/CoreServices/Finder.app"),
    ("VS Code", "Visual Studio Code.app"),
    ("Cursor", "Cursor.app"),
    ("Zed", "Zed.app"),
    ("Windsurf", "Windsurf.app"),
    ("Sublime Text", "Sublime Text.app"),
    ("Nova", "Nova.app"),
    ("BBEdit", "BBEdit.app"),
    ("Xcode", "Xcode.app"),
    ("IntelliJ IDEA", "IntelliJ IDEA.app"),
    ("IntelliJ IDEA CE", "IntelliJ IDEA CE.app"),
    ("WebStorm", "WebStorm.app"),
    ("PyCharm", "PyCharm.app"),
    ("PyCharm CE", "PyCharm CE.app"),
    ("RustRover", "RustRover.app"),
    ("GoLand", "GoLand.app"),
    ("CLion", "CLion.app"),
    ("Rider", "Rider.app"),
    ("Fleet", "Fleet.app"),
    ("Android Studio", "Android Studio.app"),
    ("Fork", "Fork.app"),
    ("Tower", "Tower.app"),
    ("GitHub Desktop", "GitHub Desktop.app"),
    ("Sourcetree", "Sourcetree.app"),
    ("Terminal", "/System/Applications/Utilities/Terminal.app"),
    ("iTerm", "iTerm.app"),
    ("Ghostty", "Ghostty.app"),
    ("Warp", "Warp.app"),
    ("WezTerm", "WezTerm.app"),
    ("Alacritty", "Alacritty.app"),
    ("kitty", "kitty.app"),
];

/// The folder-opening apps installed in /Applications or ~/Applications.
#[tauri::command(async)]
pub fn folder_apps() -> Vec<FolderApp> {
    let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
    FOLDER_APPS
        .iter()
        .filter_map(|&(name, bundle)| {
            let candidates: Vec<std::path::PathBuf> = if bundle.starts_with('/') {
                vec![bundle.into()]
            } else {
                let mut c = vec![Path::new("/Applications").join(bundle)];
                if let Some(h) = &home {
                    c.push(h.join("Applications").join(bundle));
                }
                c
            };
            candidates
                .into_iter()
                .find(|p| p.is_dir())
                .map(|p| FolderApp {
                    name,
                    path: p.to_string_lossy().into_owned(),
                })
        })
        .collect()
}

/// Open `dir` with an app from `folder_apps` (`open -a`).
#[tauri::command(async)]
pub fn open_in_app(app: String, dir: String) -> Result<(), String> {
    if !folder_apps().iter().any(|a| a.path == app) {
        return Err("That app isn't installed".into());
    }
    if !Path::new(&dir).is_dir() {
        return Err(format!("{dir} isn't a folder"));
    }
    let out = std::process::Command::new("/usr/bin/open")
        .args(["-a", &app, &dir])
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
    }
}

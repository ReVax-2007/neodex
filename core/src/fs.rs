//! Folders for the Files panel: listings, and the installed apps that can open a folder.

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

//! Files for the UI: listings and folder apps (in neodex_core::fs), opening, the viewer.
//! File commands run on the async pool (`command(async)`): plain sync commands run on the
//! main thread, so a slow volume or a huge folder would freeze the whole window.

use std::path::Path;

pub use neodex_core::fs::{FolderApp, Listing};

#[tauri::command(async)]
pub fn list_dir(path: String) -> Result<Listing, String> {
    neodex_core::fs::list_dir(path)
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

pub use neodex_core::fs::TextFile;
use neodex_core::fs::MAX_BINARY;

/// Read a file for the in-app viewer/editor.
#[tauri::command(async)]
pub fn read_text_file(path: String) -> Result<TextFile, String> {
    neodex_core::fs::read_text_file(&path)
}

/// Save from the in-app editor (temp file and rename, through symlinks).
#[tauri::command(async)]
pub fn write_text_file(path: String, text: String) -> Result<(), String> {
    neodex_core::fs::write_text_file(&path, &text)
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

#[tauri::command(async)]
pub fn folder_apps() -> Vec<FolderApp> {
    neodex_core::fs::folder_apps()
}

#[tauri::command(async)]
pub fn open_in_app(app: String, dir: String) -> Result<(), String> {
    neodex_core::fs::open_in_app(app, dir)
}

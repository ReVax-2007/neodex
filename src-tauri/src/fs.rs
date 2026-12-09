//! Files for the UI: listings and folder apps (in neodex_core::fs), opening, the viewer.
//! File commands run on the async pool (`command(async)`): plain sync commands run on the
//! main thread, so a slow volume or a huge folder would freeze the whole window.

use std::path::Path;

use serde::Serialize;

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

#[tauri::command(async)]
pub fn folder_apps() -> Vec<FolderApp> {
    neodex_core::fs::folder_apps()
}

#[tauri::command(async)]
pub fn open_in_app(app: String, dir: String) -> Result<(), String> {
    neodex_core::fs::open_in_app(app, dir)
}

//! Files for the UI: folder listings, the installed apps that can open a folder, and
//! reading and saving files for the viewer.

use std::io::Write;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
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

/// Larger files aren't opened in the viewer.
pub const MAX_TEXT: u64 = 5 * 1024 * 1024;
pub const MAX_BINARY: u64 = 40 * 1024 * 1024;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TextFile {
    /// None when the file isn't text (contains NUL bytes or invalid UTF-8) or is too large.
    pub text: Option<String>,
    pub size: u64,
    pub too_large: bool,
}

/// Read a file for the in-app viewer/editor.
pub fn read_text_file(path: &str) -> Result<TextFile, String> {
    let size = std::fs::metadata(path).map_err(|e| e.to_string())?.len();
    if size > MAX_TEXT {
        return Ok(TextFile {
            text: None,
            size,
            too_large: true,
        });
    }
    let bytes = std::fs::read(path).map_err(|e| e.to_string())?;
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
pub fn write_text_file(path: &str, text: &str) -> Result<(), String> {
    // Write through symlinks (e.g. dotfiles linked into a repo): renaming over the link
    // would replace it with a plain file and leave the real file unchanged.
    let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.into());
    let target = resolved.as_path();
    let dir = target.parent().ok_or("invalid path")?;
    let name = target.file_name().ok_or("invalid path")?.to_string_lossy();
    let old = std::fs::metadata(target).ok();
    if let Some(m) = &old {
        if m.permissions().readonly() {
            return Err("it's read-only".into());
        }
        // Another name for the same file (a hard link) would keep the old text after a rename.
        if m.nlink() > 1 {
            return std::fs::write(target, text).map_err(|e| e.to_string());
        }
    }
    let tmp = dir.join(format!(".{name}.neodex-tmp"));
    let _ = std::fs::remove_file(&tmp); // left by a crash
    let write = || -> std::io::Result<()> {
        let mut f = std::fs::OpenOptions::new().write(true).create_new(true)
            .mode(if old.is_some() { 0o600 } else { 0o666 })
            .open(&tmp)?;
        if let Some(m) = &old {
            // Permissions, ACLs and extended attributes (Finder tags). Before the text, which
            // then gives the file its new date.
            if copy_metadata(target, &tmp).is_err() {
                std::fs::set_permissions(&tmp, m.permissions())?; // e.g. a network drive
            }
        }
        f.write_all(text.as_bytes())?;
        f.sync_all()?;
        std::fs::rename(&tmp, target)
    };
    write().map_err(|e| {
        let _ = std::fs::remove_file(&tmp);
        e.to_string()
    })
}

fn copy_metadata(from: &Path, to: &Path) -> std::io::Result<()> {
    let c = |p: &Path| std::ffi::CString::new(p.as_os_str().as_bytes());
    let (from, to) = (c(from)?, c(to)?);
    // SAFETY: two valid C strings, and no state object.
    let r = unsafe { libc::copyfile(from.as_ptr(), to.as_ptr(), std::ptr::null_mut(), libc::COPYFILE_METADATA) };
    if r == 0 { Ok(()) } else { Err(std::io::Error::last_os_error()) }
}

#[cfg(test)]
mod text_tests {
    use super::*;

    #[test]
    fn saves_through_symlinks_and_reads_back() {
        let dir = std::env::temp_dir().join(format!("neodex-fs-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let real = dir.join("real.txt");
        let link = dir.join("link.txt");
        std::fs::write(&real, "old").unwrap();
        std::os::unix::fs::symlink(&real, &link).unwrap();

        write_text_file(link.to_str().unwrap(), "new").unwrap();
        assert!(std::fs::symlink_metadata(&link).unwrap().file_type().is_symlink());
        assert_eq!(read_text_file(real.to_str().unwrap()).unwrap().text.as_deref(), Some("new"));

        // Permissions and extended attributes stay, and the date is new.
        use std::os::unix::fs::PermissionsExt;
        let p = real.to_str().unwrap();
        std::fs::set_permissions(&real, std::fs::Permissions::from_mode(0o640)).unwrap();
        assert!(std::process::Command::new("xattr").args(["-w", "neodex.test", "tag", p]).status().unwrap().success());
        let before = std::fs::metadata(&real).unwrap().modified().unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        write_text_file(p, "newer").unwrap();
        let m = std::fs::metadata(&real).unwrap();
        assert_eq!(m.permissions().mode() & 0o777, 0o640);
        assert!(m.modified().unwrap() > before);
        let tag = std::process::Command::new("xattr").args(["-p", "neodex.test", p]).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&tag.stdout).trim(), "tag");
        // A hard link's other name sees the new text; a read-only file is refused.
        let hard = dir.join("hard.txt");
        std::fs::hard_link(&real, &hard).unwrap();
        write_text_file(p, "both").unwrap();
        assert_eq!(std::fs::read_to_string(&hard).unwrap(), "both");
        std::fs::set_permissions(&real, std::fs::Permissions::from_mode(0o444)).unwrap();
        assert!(write_text_file(p, "no").unwrap_err().contains("read-only"));
        assert!(!dir.join(".real.txt.neodex-tmp").exists());

        std::fs::write(dir.join("bin"), [0u8, 1, 2]).unwrap();
        assert!(read_text_file(dir.join("bin").to_str().unwrap()).unwrap().text.is_none());
        std::fs::remove_dir_all(&dir).unwrap();
    }
}

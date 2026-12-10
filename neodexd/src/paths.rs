//! Where `neodexd` keeps its socket and saved workspaces.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

pub fn home() -> PathBuf {
    std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| "/".into())
}

/// `$NEODEXD_DIR`, else `~/Library/Application Support/neoDEX`.
pub fn default_dir() -> PathBuf {
    std::env::var_os("NEODEXD_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| home().join("Library/Application Support/neoDEX"))
}

pub fn socket(dir: &Path) -> PathBuf {
    dir.join("neodexd.sock")
}

pub fn saved_dir(dir: &Path) -> PathBuf {
    dir.join("workspaces")
}

/// A saved workspace's file. `name` must have passed `layout::check_name`.
pub fn saved(dir: &Path, name: &str) -> PathBuf {
    saved_dir(dir).join(format!("{name}.json"))
}

/// While this file exists, `attach-pane` colours output (see `highlight`).
pub fn highlight_flag(dir: &Path) -> PathBuf {
    dir.join("highlight")
}

/// Create the folders, readable only by you (the socket gives control of your shells).
pub fn prepare(dir: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(saved_dir(dir))?;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    std::fs::set_permissions(saved_dir(dir), std::fs::Permissions::from_mode(0o700))
}

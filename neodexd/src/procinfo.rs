//! A process's folder and name, from the kernel (macOS `proc_pidinfo` / `proc_name`).

use std::ffi::{c_void, CStr};

#[cfg(target_os = "macos")]
pub fn cwd(pid: i32) -> Option<String> {
    // SAFETY: a zeroed plain-C struct, filled by the kernel up to its size.
    let mut info: libc::proc_vnodepathinfo = unsafe { std::mem::zeroed() };
    let size = std::mem::size_of::<libc::proc_vnodepathinfo>() as i32;
    let n = unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDVNODEPATHINFO, 0, &mut info as *mut _ as *mut c_void, size) };
    if n < size {
        return None;
    }
    // vip_path is MAXPATHLEN (1024) chars, declared as [[c_char; 32]; 32]; NUL-terminated.
    let bytes: &[u8; 1024] = unsafe { &*(info.pvi_cdir.vip_path.as_ptr() as *const [u8; 1024]) };
    let s = CStr::from_bytes_until_nul(bytes).ok()?.to_str().ok()?;
    (!s.is_empty()).then(|| s.to_string())
}

#[cfg(target_os = "macos")]
pub fn name(pid: i32) -> Option<String> {
    let mut buf = [0u8; 256];
    // SAFETY: the buffer and its length.
    let n = unsafe { libc::proc_name(pid, buf.as_mut_ptr() as *mut c_void, buf.len() as u32) };
    (n > 0).then(|| String::from_utf8_lossy(&buf[..n as usize]).into_owned())
}

#[cfg(not(target_os = "macos"))]
pub fn cwd(pid: i32) -> Option<String> {
    std::fs::read_link(format!("/proc/{pid}/cwd")).ok().map(|p| p.to_string_lossy().into_owned())
}

#[cfg(not(target_os = "macos"))]
pub fn name(pid: i32) -> Option<String> {
    std::fs::read_to_string(format!("/proc/{pid}/comm")).ok().map(|s| s.trim().to_string())
}

#[cfg(test)]
mod tests {
    #[test]
    fn reads_this_process() {
        let pid = std::process::id() as i32;
        let here = std::env::current_dir().unwrap().canonicalize().unwrap();
        assert_eq!(super::cwd(pid).map(std::path::PathBuf::from), Some(here));
        assert!(super::name(pid).is_some());
    }
}

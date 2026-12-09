//! The shared core for Swift: a few C functions, results as JSON strings the caller
//! frees with `neodex_string_free`. See native/app/Sources/CNeodexCore/neodex_core.h.

use std::ffi::{c_char, CStr, CString};

use neodex_core::stats::{self, Sampler};

fn out(json: String) -> *mut c_char {
    CString::new(json).map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

fn arg(p: *const c_char) -> String {
    if p.is_null() {
        return String::new();
    }
    // SAFETY: the caller passes a NUL-terminated string that lives for the call.
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

/// A sampler, or null if stats can't be read. Free with `neodex_sampler_free`.
#[no_mangle]
pub extern "C" fn neodex_sampler_new() -> *mut Sampler {
    Sampler::new().map(|s| Box::into_raw(Box::new(s))).unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `s` came from `neodex_sampler_new` and isn't used after this.
#[no_mangle]
pub unsafe extern "C" fn neodex_sampler_free(s: *mut Sampler) {
    if !s.is_null() {
        drop(Box::from_raw(s));
    }
}

/// A snapshot (CPU, memory, battery, top processes) as JSON.
///
/// # Safety
/// `s` came from `neodex_sampler_new`; one thread at a time.
#[no_mangle]
pub unsafe extern "C" fn neodex_sample(s: *mut Sampler) -> *mut c_char {
    match s.as_mut() {
        Some(s) => out(serde_json::to_string(&s.sample()).unwrap_or_default()),
        None => std::ptr::null_mut(),
    }
}

/// The machine: model, chip, cores, as JSON.
#[no_mangle]
pub extern "C" fn neodex_system_info() -> *mut c_char {
    out(serde_json::to_string(&stats::system_info()).unwrap_or_default())
}

/// Processes whose name contains `query`, sorted by "cpu" or "mem", as JSON.
#[no_mangle]
pub extern "C" fn neodex_find_processes(query: *const c_char, sort: *const c_char) -> *mut c_char {
    out(serde_json::to_string(&stats::find_processes(&arg(query), &arg(sort))).unwrap_or_default())
}

/// Quit (or force quit) a process: null when done, else the reason it wasn't.
#[no_mangle]
pub extern "C" fn neodex_kill_process(pid: u32, force: bool) -> *mut c_char {
    match stats::kill_process(pid, force) {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => out(e),
    }
}

/// # Safety
/// `p` came from one of these functions (or is null).
#[no_mangle]
pub unsafe extern "C" fn neodex_string_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p));
    }
}

//! neoDEX's shared core, used by the legacy Tauri app (`legacy/src-tauri`) and the native app
//! (through `corelib`'s C interface).

pub mod about;
pub mod approvals;
pub mod claude;
pub mod commands;
pub mod fs;
pub mod http;
pub mod net;
pub mod power;
pub mod stats;
pub mod tasks;

//! neoDEX's shared core, used by the Tauri app (`src-tauri`) and the native app
//! (through `native/corelib`'s C interface).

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

//! The About panel's facts (neodex_core::about), read once off the main thread.

pub use neodex_core::about::About;

#[tauri::command]
pub async fn about() -> About {
    tauri::async_runtime::spawn_blocking(|| neodex_core::about::read(env!("CARGO_PKG_VERSION")))
        .await
        .unwrap_or_default()
}

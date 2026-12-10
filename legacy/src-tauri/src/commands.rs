//! The Commands panel's aliases and most used commands (neodex_core::commands).

use neodex_core::commands::ShellCommands;

#[tauri::command]
pub async fn shell_commands() -> Result<ShellCommands, String> {
    tauri::async_runtime::spawn_blocking(neodex_core::commands::read)
        .await
        .map_err(|e| e.to_string())
}

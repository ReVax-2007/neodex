//! Agent permission requests (neodex_core::approvals) as Tauri events and commands, and
//! the `neodex` CLI's endpoint on the same port.

use std::sync::Arc;

use neodex_core::approvals::{ApprovalRequest, Approvals, Event};
use tauri::{AppHandle, Emitter, Manager, State, UserAttentionType};

pub use neodex_core::approvals::port;

#[derive(Default)]
pub struct Pending(pub Arc<Approvals>);

pub fn spawn_server(app: AppHandle) {
    let approvals = app.state::<Pending>().0.clone();
    let events = app.clone();
    let cli = app.clone();
    let started = approvals.serve(
        move |e| match e {
            Event::Request(r) => {
                let _ = events.emit("approval-request", r);
                if let Some(w) = crate::windows::current(&events) {
                    let _ = w.request_user_attention(Some(UserAttentionType::Informational));
                }
            }
            Event::Closed(id) => {
                let _ = events.emit("approval-closed", id);
            }
        },
        Some(Arc::new(move |req| crate::cli::handle(&cli, req))),
    );
    if let Err(e) = started {
        eprintln!("approvals: {e}");
    }
}

/// Requests still waiting for an answer, oldest first.
#[tauri::command]
pub fn approval_pending(pending: State<'_, Pending>) -> Vec<ApprovalRequest> {
    pending.0.pending()
}

#[tauri::command]
pub fn approval_respond(pending: State<'_, Pending>, id: u64, allow: bool) -> Result<(), String> {
    pending.0.respond(id, allow)
}

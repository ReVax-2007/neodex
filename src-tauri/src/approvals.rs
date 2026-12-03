//! AI agent permission requests shown as an in-app popup.
//!
//! Agents call a local HTTP endpoint from a hook and block until the user answers.
//! Claude Code and Codex: a `PermissionRequest` hook running
//!   curl -s --max-time 600 -X POST http://127.0.0.1:47821/hooks/<claude|codex>/permission \
//!        -H "Content-Type: application/json" --data-binary @-
//! If neoDEX isn't running or the popup isn't answered in time, the hook prints nothing
//! and Claude Code falls back to its own prompt. When the agent stops waiting (curl timed
//! out or was killed because the user answered in the terminal) the popup closes too.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, RecvTimeoutError, Sender};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager, State, UserAttentionType};

pub const PORT: u16 = 47821;
const ANSWER_TIMEOUT: Duration = Duration::from_secs(9 * 60);
/// How often a waiting request checks whether its agent is still connected.
const PEER_CHECK: Duration = Duration::from_secs(2);
const MAX_BODY: u64 = 1 << 20;

#[derive(Default)]
pub struct Pending {
    next_id: AtomicU64,
    /// Open requests, kept so a UI that (re)loads after the event fired can still show them.
    waiting: Mutex<HashMap<u64, (ApprovalRequest, Sender<bool>)>>,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ApprovalRequest {
    id: u64,
    agent: &'static str,
    tool: String,
    /// Tool input (command, file path, diff…) exactly as the agent sent it.
    input: Value,
    cwd: Option<String>,
}

pub fn port() -> u16 {
    std::env::var("NEODEX_APPROVAL_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(PORT)
}

pub fn spawn_server(app: AppHandle) {
    let server = match tiny_http::Server::http(("127.0.0.1", port())) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("approvals: cannot listen on 127.0.0.1:{}: {e}", port());
            return;
        }
    };
    std::thread::Builder::new()
        .name("approvals".into())
        .spawn(move || {
            for req in server.incoming_requests() {
                let app = app.clone();
                // Each request blocks until answered, so handle each on its own thread.
                std::thread::spawn(move || handle(app, req));
            }
        })
        .expect("failed to start approvals thread");
}

fn handle(app: AppHandle, mut req: tiny_http::Request) {
    let respond = |req: tiny_http::Request, code: u16, body: String| {
        let header = tiny_http::Header::from_bytes("Content-Type", "application/json").unwrap();
        let _ = req.respond(
            tiny_http::Response::from_string(body)
                .with_status_code(code)
                .with_header(header),
        );
    };

    // Browsers always send Origin; agents' hook scripts (curl) don't. Rejecting it stops
    // web pages from spamming the popup via cross-site requests to localhost.
    let from_browser = req.headers().iter().any(|h| h.field.equiv("Origin"));
    if !from_browser && *req.method() == tiny_http::Method::Post && req.url() == "/cli" {
        return crate::cli::handle(&app, req);
    }
    let agent = (!from_browser && *req.method() == tiny_http::Method::Post)
        .then(|| agent_for(req.url()))
        .flatten();
    let Some(agent) = agent else {
        return respond(req, 404, "{}".into());
    };

    let mut body = String::new();
    if std::io::Read::read_to_string(
        &mut std::io::Read::take(req.as_reader(), MAX_BODY),
        &mut body,
    )
    .is_err()
    {
        return respond(req, 400, "{}".into());
    }
    let Ok(hook) = serde_json::from_str::<Value>(&body) else {
        return respond(req, 400, "{}".into());
    };

    let pending = app.state::<Pending>();
    let id = pending.next_id.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = channel();

    let request = ApprovalRequest {
        id,
        agent,
        tool: hook["tool_name"]
            .as_str()
            .unwrap_or("unknown tool")
            .to_string(),
        input: hook["tool_input"].clone(),
        cwd: hook["cwd"].as_str().map(str::to_string),
    };
    pending
        .waiting
        .lock()
        .unwrap()
        .insert(id, (request.clone(), tx));
    let _ = app.emit("approval-request", request);
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.request_user_attention(Some(UserAttentionType::Informational));
    }

    // Wait for the user, the deadline, or the agent hanging up, whichever comes first.
    let peer = req.remote_addr().copied();
    let deadline = Instant::now() + ANSWER_TIMEOUT;
    let answer = loop {
        let left = deadline.saturating_duration_since(Instant::now());
        match rx.recv_timeout(left.min(PEER_CHECK)) {
            Ok(a) => break Some(a),
            Err(RecvTimeoutError::Disconnected) => break None,
            Err(RecvTimeoutError::Timeout) => {
                if left <= PEER_CHECK || peer.is_some_and(peer_closed) {
                    break None;
                }
            }
        }
    };
    pending.waiting.lock().unwrap().remove(&id);
    let _ = app.emit("approval-closed", id);

    // No answer: empty object, so the agent shows its own prompt instead.
    let decision = match answer {
        Some(true) => json!({ "behavior": "allow" }),
        Some(false) => json!({ "behavior": "deny", "message": "Denied by the user in neoDEX." }),
        None => return respond(req, 200, "{}".into()),
    };
    let out = json!({
        "hookSpecificOutput": { "hookEventName": "PermissionRequest", "decision": decision }
    });
    respond(req, 200, out.to_string());
}

/// The agent a hook URL belongs to. Claude Code and Codex send the same `PermissionRequest`
/// JSON and take the same decision back.
fn agent_for(url: &str) -> Option<&'static str> {
    match url {
        "/hooks/claude/permission" => Some("Claude Code"),
        "/hooks/codex/permission" => Some("Codex"),
        _ => None,
    }
}

/// True once the client at `peer` has closed its connection to us (FIN or reset).
///
/// tiny_http doesn't expose the request's socket, so find our end of it among this
/// process's descriptors: a socket on our port whose peer is `peer`. tiny_http keeps it
/// open until we respond, and nothing reads it meanwhile, so a non-blocking peek is
/// safe: 0 bytes means the peer hung up.
#[cfg(unix)]
fn peer_closed(peer: SocketAddr) -> bool {
    use std::net::{IpAddr, Ipv4Addr};
    fn addr_of(
        fd: libc::c_int,
        get: unsafe extern "C" fn(
            libc::c_int,
            *mut libc::sockaddr,
            *mut libc::socklen_t,
        ) -> libc::c_int,
    ) -> Option<SocketAddr> {
        // SAFETY: sockaddr_in is plain data and the length passed matches its size.
        unsafe {
            let mut sa: libc::sockaddr_in = std::mem::zeroed();
            let mut len = std::mem::size_of::<libc::sockaddr_in>() as libc::socklen_t;
            if get(fd, &mut sa as *mut _ as *mut libc::sockaddr, &mut len) != 0
                || sa.sin_family as libc::c_int != libc::AF_INET
            {
                return None;
            }
            let ip = Ipv4Addr::from(u32::from_be(sa.sin_addr.s_addr));
            Some(SocketAddr::new(IpAddr::V4(ip), u16::from_be(sa.sin_port)))
        }
    }
    // SAFETY: getdtablesize has no preconditions.
    let max = unsafe { libc::getdtablesize() }.clamp(0, 16_384);
    for fd in 0..max {
        if addr_of(fd, libc::getpeername) != Some(peer)
            || addr_of(fd, libc::getsockname).map(|a| a.port()) != Some(port())
        {
            continue;
        }
        let mut byte = 0u8;
        // SAFETY: one-byte buffer we own; MSG_PEEK leaves the socket's data untouched.
        let n = unsafe {
            libc::recv(
                fd,
                &mut byte as *mut u8 as *mut libc::c_void,
                1,
                libc::MSG_PEEK | libc::MSG_DONTWAIT,
            )
        };
        if n == 0 {
            return true;
        }
        if n < 0 {
            let err = std::io::Error::last_os_error().raw_os_error();
            return !matches!(err, Some(libc::EAGAIN) | Some(libc::EINTR));
        }
        return false;
    }
    false
}

#[cfg(not(unix))]
fn peer_closed(_peer: SocketAddr) -> bool {
    false
}

/// Requests still waiting for an answer, oldest first.
#[tauri::command]
pub fn approval_pending(pending: State<'_, Pending>) -> Vec<ApprovalRequest> {
    let mut open: Vec<_> = pending
        .waiting
        .lock()
        .unwrap()
        .values()
        .map(|(r, _)| r.clone())
        .collect();
    open.sort_by_key(|r| r.id);
    open
}

#[tauri::command]
pub fn approval_respond(pending: State<'_, Pending>, id: u64, allow: bool) -> Result<(), String> {
    let (_, tx) = pending
        .waiting
        .lock()
        .unwrap()
        .remove(&id)
        .ok_or("request already closed")?;
    tx.send(allow)
        .map_err(|_| "agent stopped waiting".to_string())
}

#[cfg(test)]
mod tests {
    use super::agent_for;

    #[test]
    fn hook_urls_name_their_agent() {
        assert_eq!(agent_for("/hooks/claude/permission"), Some("Claude Code"));
        assert_eq!(agent_for("/hooks/codex/permission"), Some("Codex"));
        assert_eq!(agent_for("/hooks/other/permission"), None);
        assert_eq!(agent_for("/cli"), None);
    }
}

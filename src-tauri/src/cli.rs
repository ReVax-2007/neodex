//! The `neodex` command line (`neodex ls`, `split`, `send`, `capture`…), for scripts and
//! agents running inside neoDEX's shells.
//!
//! `bin/neodex` POSTs its arguments, NUL-separated, to 127.0.0.1:<port>/cli with the
//! token from `<app data>/cli-token` (owner-only, new every launch). Panes, layout and
//! screen contents live in the UI, so the request is handed to it as a `cli-request`
//! event and answered through `cli_respond`.
//!
//! Without the token, other local users, and web pages (which can't read the file and are
//! rejected by their Origin header anyway), can't type into the user's shells.

use std::collections::HashMap;
use std::io::Read;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::Mutex;
use std::time::Duration;

use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager, State};

const MAX_BODY: u64 = 256 * 1024;
const ANSWER_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Default)]
pub struct Cli {
    token: Mutex<String>,
    next_id: AtomicU64,
    waiting: Mutex<HashMap<u64, Sender<(bool, String)>>>,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct CliRequest {
    id: u64,
    argv: Vec<String>,
    /// The pane the command was run from ($NEODEX_PANE), if any.
    pane: Option<u32>,
}

/// Create this launch's token and write it where `bin/neodex` looks for it.
pub fn init(app: &AppHandle) {
    let mut bytes = [0u8; 24];
    let random = std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut bytes));
    if random.is_err() {
        eprintln!("cli: no randomness available; the neodex command is disabled");
        return;
    }
    let token: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    let Ok(dir) = app.path().app_data_dir() else {
        return;
    };
    if let Err(e) = write_private(&dir.join("cli-token"), &token) {
        eprintln!("cli: couldn't write the token: {e}");
        return;
    }
    *app.state::<Cli>().token.lock().unwrap() = token;
}

fn write_private(path: &std::path::Path, text: &str) -> std::io::Result<()> {
    use std::io::Write;
    std::fs::create_dir_all(path.parent().unwrap())?;
    let tmp = path.with_extension("tmp");
    let _ = std::fs::remove_file(&tmp);
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut opts, 0o600);
    opts.open(&tmp)?.write_all(text.as_bytes())?;
    std::fs::rename(&tmp, path)
}

fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub fn handle(app: &AppHandle, mut req: tiny_http::Request) {
    let respond = |req: tiny_http::Request, code: u16, body: String| {
        let header =
            tiny_http::Header::from_bytes("Content-Type", "text/plain; charset=utf-8").unwrap();
        let _ = req.respond(
            tiny_http::Response::from_string(body)
                .with_status_code(code)
                .with_header(header),
        );
    };
    let cli = app.state::<Cli>();
    let token = cli.token.lock().unwrap().clone();
    let given = req
        .headers()
        .iter()
        .find(|h| h.field.equiv("X-Neodex-Token"))
        .map(|h| h.value.as_str().to_owned());
    if token.is_empty() || !given.is_some_and(|g| same(g.as_bytes(), token.as_bytes())) {
        return respond(
            req,
            403,
            "neodex: not authorized (is this the running neoDEX?)\n".into(),
        );
    }
    let pane = req
        .headers()
        .iter()
        .find(|h| h.field.equiv("X-Neodex-Pane"))
        .and_then(|h| h.value.as_str().parse().ok());

    let mut body = Vec::new();
    if req
        .as_reader()
        .take(MAX_BODY)
        .read_to_end(&mut body)
        .is_err()
    {
        return respond(req, 400, "neodex: couldn't read the request\n".into());
    }
    let argv: Vec<String> = body
        .split(|b| *b == 0)
        .map(|a| String::from_utf8_lossy(a).into_owned())
        .collect::<Vec<_>>();
    // `printf '%s\0'` ends with a NUL, leaving one empty trailing piece.
    let argv = match argv.split_last() {
        Some((last, rest)) if last.is_empty() => rest.to_vec(),
        _ => argv,
    };

    let id = cli.next_id.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = channel();
    cli.waiting.lock().unwrap().insert(id, tx);
    // To the window showing the pane it was run in, else the one you're using.
    let target = pane
        .and_then(|p| crate::pty::window_of_pane(app, p))
        .and_then(|l| app.get_webview_window(&l))
        .or_else(|| crate::windows::current(app));
    if let Some(w) = target {
        let _ = w.emit_to(w.label(), "cli-request", CliRequest { id, argv, pane });
    }
    let answer = rx.recv_timeout(ANSWER_TIMEOUT);
    cli.waiting.lock().unwrap().remove(&id);
    match answer {
        Ok((true, out)) => respond(req, 200, out),
        Ok((false, out)) => respond(req, 400, out),
        Err(_) => respond(req, 504, "neodex: neoDEX didn't answer\n".into()),
    }
}

#[tauri::command]
pub fn cli_respond(cli: State<'_, Cli>, id: u64, ok: bool, output: String) {
    if let Some(tx) = cli.waiting.lock().unwrap().remove(&id) {
        let _ = tx.send((ok, output));
    }
}

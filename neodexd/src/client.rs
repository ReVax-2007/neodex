//! Talking to `neodexd`: control requests, and `attach-pane`, which relays a terminal to a
//! pane (the native app runs it as each libghostty pane's command).

use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::process::{Command, Stdio};
use std::time::Duration;

use serde_json::Value;

use crate::highlight::{Highlighter, RuleBook};
use crate::paths;
use crate::proto::{self, Hello, Reply, Request};

pub fn connect(dir: &Path) -> io::Result<UnixStream> {
    UnixStream::connect(paths::socket(dir))
}

/// Connect, starting the daemon (`exe serve`, detached from this terminal) if it isn't running.
pub fn connect_or_start(dir: &Path, exe: &Path) -> io::Result<UnixStream> {
    if let Ok(s) = connect(dir) {
        return Ok(s);
    }
    Command::new(exe)
        .arg("serve")
        .env("NEODEXD_DIR", dir)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0) // not killed with the terminal that started it
        .spawn()?;
    let mut last = None;
    for _ in 0..60 {
        std::thread::sleep(Duration::from_millis(50));
        match connect(dir) {
            Ok(s) => return Ok(s),
            Err(e) => last = Some(e),
        }
    }
    Err(last.unwrap_or_else(|| io::Error::other("neodexd didn't start")))
}

fn send_line(w: &mut impl Write, v: &impl serde::Serialize) -> io::Result<()> {
    let mut s = serde_json::to_string(v).map_err(io::Error::other)?;
    s.push('\n');
    w.write_all(s.as_bytes())?;
    w.flush()
}

fn read_reply(r: &mut impl BufRead) -> io::Result<Result<Value, String>> {
    let mut line = String::new();
    if r.read_line(&mut line)? == 0 {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    let rep: Reply = serde_json::from_str(&line).map_err(io::Error::other)?;
    Ok(if rep.ok { Ok(rep.data.unwrap_or(Value::Null)) } else { Err(rep.error.unwrap_or_default()) })
}

/// A control connection.
pub struct Control {
    r: BufReader<UnixStream>,
    w: UnixStream,
}

impl Control {
    pub fn new(stream: UnixStream) -> io::Result<Self> {
        let mut w = stream.try_clone()?;
        let mut r = BufReader::new(stream);
        send_line(&mut w, &Hello::Control)?;
        read_reply(&mut r)?.map_err(io::Error::other)?;
        Ok(Control { r, w })
    }

    /// Send a request; the daemon's answer, or its error message.
    pub fn request(&mut self, req: &Request) -> io::Result<Result<Value, String>> {
        send_line(&mut self.w, req)?;
        read_reply(&mut self.r)
    }
}

/// An attach connection, past the handshake: read frames from `.0`, write frames to `.1`.
pub fn attach(stream: UnixStream, pane: u32, cols: u16, rows: u16) -> io::Result<(BufReader<UnixStream>, UnixStream)> {
    let mut w = stream.try_clone()?;
    let mut r = BufReader::new(stream);
    send_line(&mut w, &Hello::Attach { pane, cols, rows })?;
    read_reply(&mut r)?.map_err(io::Error::other)?;
    Ok((r, w))
}

// ── attach-pane: this terminal becomes the pane ─────────────────────────────────────

/// Raw mode while relaying; the terminal's settings come back on drop.
struct RawMode(Option<libc::termios>);

impl RawMode {
    fn enable() -> Self {
        // SAFETY: termios calls on stdin with a zeroed struct they fill in.
        unsafe {
            if libc::isatty(0) == 0 {
                return RawMode(None);
            }
            let mut t: libc::termios = std::mem::zeroed();
            if libc::tcgetattr(0, &mut t) != 0 {
                return RawMode(None);
            }
            let saved = t;
            libc::cfmakeraw(&mut t);
            libc::tcsetattr(0, libc::TCSANOW, &t);
            RawMode(Some(saved))
        }
    }
}

impl Drop for RawMode {
    fn drop(&mut self) {
        if let Some(t) = self.0 {
            // SAFETY: restoring the settings read in `enable`.
            unsafe { libc::tcsetattr(0, libc::TCSANOW, &t) };
        }
    }
}

fn term_size() -> (u16, u16) {
    // SAFETY: TIOCGWINSZ fills a zeroed winsize.
    let mut ws: libc::winsize = unsafe { std::mem::zeroed() };
    let ok = unsafe { libc::ioctl(1, libc::TIOCGWINSZ, &mut ws) } == 0 && ws.ws_col > 0;
    if ok { (ws.ws_col, ws.ws_row) } else { (80, 24) }
}

/// Relay this terminal to `pane` until the pane's shell exits (its exit code) or the daemon
/// goes away. Closing the terminal just detaches: the shell keeps running.
pub fn attach_pane(dir: &Path, exe: &Path, pane: u32) -> io::Result<i32> {
    let (cols, rows) = term_size();
    let (mut r, w) = attach(connect_or_start(dir, exe)?, pane, cols, rows)?;
    let _raw = RawMode::enable();
    let mut out = io::stdout().lock();
    let (rules, _) = RuleBook::load(&paths::home().join(".config/neodex/highlight.toml"));
    let mut hl = Highlighter::new(rules, paths::highlight_flag(dir));
    // Start from a clean screen: whatever ran before us (macOS `login` prints "Last login")
    // isn't part of the pane, whose own output is replayed next.
    // SAFETY: isatty on stdout.
    if unsafe { libc::isatty(1) } == 1 {
        out.write_all(b"\x1b[H\x1b[2J\x1b[3J")?;
    }

    // The connection keys and sizes go to: swapped when we attach again.
    let conn = Arc::new(Mutex::new(w));
    let send = |conn: &Arc<Mutex<UnixStream>>, kind: u8, data: &[u8]| {
        let mut w = conn.lock().unwrap_or_else(|e| e.into_inner());
        proto::write_frame(&mut *w, kind, data)
    };
    // Keys → pane. A failed write is dropped: either we're attaching again or about to exit.
    let keys = conn.clone();
    std::thread::spawn(move || {
        let mut stdin = io::stdin().lock();
        let mut buf = [0u8; 8192];
        loop {
            match stdin.read(&mut buf) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    let _ = send(&keys, proto::INPUT, &buf[..n]);
                }
            }
        }
    });
    // Size changes → pane (checked often; cheaper and simpler than a SIGWINCH handler).
    let sizes = conn.clone();
    std::thread::spawn(move || {
        let mut last = (cols, rows);
        loop {
            std::thread::sleep(Duration::from_millis(150));
            let now = term_size();
            if now != last {
                last = now;
                let _ = send(&sizes, proto::RESIZE, &proto::resize_data(now.0, now.1));
            }
        }
    });
    // Pane → screen.
    loop {
        match proto::read_frame(&mut r) {
            Ok((proto::OUTPUT, data)) => {
                out.write_all(&hl.process(&data))?;
                out.flush()?;
            }
            Ok((proto::PROGRAM, name)) => hl.set_program(&String::from_utf8_lossy(&name)),
            Ok((proto::EXIT, data)) => {
                return Ok(data.try_into().map(i32::from_be_bytes).unwrap_or(0));
            }
            Ok(_) => {}
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => {
                // Cut off without an exit: the daemon dropped us for falling behind. Attach
                // again (the replay redraws the screen); if the pane or daemon is gone, stop.
                let (cols, rows) = term_size();
                let Ok((r2, w2)) = connect(dir).and_then(|s| attach(s, pane, cols, rows)) else {
                    return Ok(0);
                };
                out.write_all(b"\x1b[H\x1b[2J\x1b[3J")?;
                r = r2;
                *conn.lock().unwrap_or_else(|e| e.into_inner()) = w2;
            }
            Err(e) => return Err(e),
        }
    }
}

//! The daemon: owns every pane's shell, keeps workspaces, saves them for resurrection.
//!
//! Locking: one mutex over all state, never held while writing to a terminal or a shell,
//! which can block. Each client has a lock for turns at writing to it, and each pane's input
//! has its own, so one that stops reading holds up its own pane only. A client that takes
//! nothing for two seconds is cut off (`attach-pane` attaches again and gets the replay).

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::io::AsRawFd;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use portable_pty::{native_pty_system, ChildKiller, CommandBuilder, MasterPty, PtySize};
use serde_json::{json, Value};

use crate::layout::{self, Workspace};
use crate::paths;
use crate::procinfo;
use crate::proto::{self, Hello, PaneInfo, Reply, Request, Summary};

/// Output kept per pane for replay when a terminal attaches again.
const REPLAY_BYTES: usize = 1 << 20;
/// How often live workspaces are saved (their panes' folders change as you `cd`).
const SAVE_EVERY: Duration = Duration::from_secs(10);

struct Ring(VecDeque<u8>);
impl Ring {
    fn push(&mut self, data: &[u8]) {
        let data = &data[data.len().saturating_sub(REPLAY_BYTES)..];
        let excess = (self.0.len() + data.len()).saturating_sub(REPLAY_BYTES);
        self.0.drain(..excess);
        self.0.extend(data);
    }
    fn contents(&self) -> Vec<u8> {
        self.0.iter().copied().collect()
    }
}

/// An attached terminal.
struct Client {
    id: u64,
    stream: UnixStream,
    /// Held while writing. Taken before the state lock is let go by an attach, so that the
    /// replay goes out before any output that isn't in it.
    turn: Mutex<()>,
}

impl Client {
    fn turn(&self) -> MutexGuard<'_, ()> {
        self.turn.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Say the shell ended, and hang up.
    fn end(&self, code: i32) {
        let _ = proto::write_frame(&mut &self.stream, proto::EXIT, &code.to_be_bytes());
        let _ = self.stream.shutdown(std::net::Shutdown::Both);
    }
}

struct Pane {
    ws: String,
    master: Box<dyn MasterPty + Send>,
    /// Its own lock: a program that stops reading its input blocks this, not the daemon.
    writer: Writer,
    killer: Box<dyn ChildKiller + Send + Sync>,
    pid: Option<u32>,
    ring: Ring,
    clients: Vec<Arc<Client>>,
    size: (u16, u16),
    started: Instant,
    /// The program in front when output was last read, as told to the clients.
    program: String,
    /// Something was typed into it.
    typed: bool,
    /// The shell has exited and been reaped, so its pid means nothing any more.
    reaped: Arc<AtomicBool>,
}

/// A shell that ends sooner than this, with nothing typed into it, didn't really start (a
/// login file that fails, a wrong $SHELL): not a reason to change or delete the saved workspace.
const STARTED_AFTER: Duration = Duration::from_secs(3);
/// How long a closed pane's shell gets to end before it's killed outright.
const KILL_AFTER: Duration = Duration::from_secs(3);

struct State {
    panes: HashMap<u32, Pane>,
    workspaces: BTreeMap<String, Workspace>,
    next_pane: u32,
    next_client: u64,
    dir: PathBuf,
}

type Shared = Arc<Mutex<State>>;
type Writer = Arc<Mutex<Box<dyn Write + Send>>>;

/// Type into a pane. Call it without the state lock held: the write blocks while the
/// pane's program isn't reading.
fn type_into(w: &Writer, data: &[u8]) -> io::Result<()> {
    let mut w = w.lock().unwrap_or_else(|e| e.into_inner());
    w.write_all(data)?;
    w.flush()
}

fn lock(s: &Shared) -> MutexGuard<'_, State> {
    s.lock().unwrap_or_else(|e| e.into_inner())
}

/// Run the daemon on `dir`'s socket until a `stop` request. Fails if one already runs there.
pub fn serve(dir: &Path) -> io::Result<()> {
    raise_file_limit();
    paths::prepare(dir)?;
    let sock = paths::socket(dir);
    if sock.exists() {
        if UnixStream::connect(&sock).is_ok() {
            return Err(io::Error::new(io::ErrorKind::AddrInUse, "neodexd is already running"));
        }
        std::fs::remove_file(&sock)?; // left by a daemon that crashed
    }
    let listener = UnixListener::bind(&sock)?;
    std::fs::set_permissions(&sock, std::fs::Permissions::from_mode(0o600))?;

    let shared: Shared = Arc::new(Mutex::new(State {
        panes: HashMap::new(),
        workspaces: BTreeMap::new(),
        next_pane: 1,
        next_client: 1,
        dir: dir.to_path_buf(),
    }));
    let stop = Arc::new(AtomicBool::new(false));

    {
        let shared = shared.clone();
        let stop = stop.clone();
        std::thread::spawn(move || loop {
            std::thread::sleep(SAVE_EVERY);
            if stop.load(Ordering::SeqCst) {
                break;
            }
            let st = lock(&shared);
            for name in st.workspaces.keys() {
                save(&st, name);
            }
        });
    }

    for conn in listener.incoming() {
        if stop.load(Ordering::SeqCst) {
            break;
        }
        let Ok(conn) = conn else { continue };
        if !same_user(&conn) {
            continue; // the socket is 0600 in a 0700 folder; this is belt and braces
        }
        let shared = shared.clone();
        let stop = stop.clone();
        let sock = sock.clone();
        std::thread::spawn(move || {
            if let Err(e) = handle(conn, &shared, &stop, &sock) {
                if e.kind() != io::ErrorKind::UnexpectedEof {
                    eprintln!("neodexd: connection: {e}");
                }
            }
        });
    }

    // Stopping: save, end every shell, remove the socket.
    let mut st = lock(&shared);
    let names: Vec<String> = st.workspaces.keys().cloned().collect();
    for name in &names {
        save(&st, name);
    }
    for (_, mut p) in st.panes.drain() {
        let _ = p.killer.kill();
    }
    st.workspaces.clear();
    let _ = std::fs::remove_file(&sock);
    Ok(())
}

/// Each pane takes up to six file descriptors; macOS starts programs with room for 256.
fn raise_file_limit() {
    // SAFETY: plain calls on a local struct.
    unsafe {
        let mut l = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
        if libc::getrlimit(libc::RLIMIT_NOFILE, &mut l) == 0 && l.rlim_cur < 10240 {
            l.rlim_cur = l.rlim_max.min(10240);
            libc::setrlimit(libc::RLIMIT_NOFILE, &l);
        }
    }
}

fn same_user(s: &UnixStream) -> bool {
    let (mut uid, mut gid) = (0, 0);
    // SAFETY: a connected socket's fd and two out-params.
    let r = unsafe { libc::getpeereid(s.as_raw_fd(), &mut uid, &mut gid) };
    // SAFETY: no arguments.
    r == 0 && uid == unsafe { libc::geteuid() }
}

fn handle(conn: UnixStream, shared: &Shared, stop: &AtomicBool, sock: &Path) -> io::Result<()> {
    let mut w = conn.try_clone()?;
    let mut r = BufReader::new(conn);
    let mut line = String::new();
    if r.read_line(&mut line)? == 0 {
        return Ok(());
    }
    match serde_json::from_str::<Hello>(&line) {
        Ok(Hello::Control) => control(r, w, shared, stop, sock),
        Ok(Hello::Attach { pane, cols, rows }) => attach(r, w, shared, pane, cols, rows),
        Err(e) => reply(&mut w, Err(format!("bad hello: {e}"))),
    }
}

fn reply(w: &mut impl Write, r: Result<Value, String>) -> io::Result<()> {
    let msg = match r {
        Ok(v) => Reply { ok: true, data: (!v.is_null()).then_some(v), error: None },
        Err(e) => Reply { ok: false, data: None, error: Some(e) },
    };
    let mut s = serde_json::to_string(&msg).expect("replies serialize");
    s.push('\n');
    w.write_all(s.as_bytes())?;
    w.flush()
}

// ── Attaching ───────────────────────────────────────────────────────────────────────

fn attach(mut r: BufReader<UnixStream>, mut w: UnixStream, shared: &Shared, pane: u32, cols: u16, rows: u16) -> io::Result<()> {
    w.set_write_timeout(Some(Duration::from_secs(2)))?;
    let client = {
        let mut st = lock(shared);
        let id = st.next_client;
        st.next_client += 1;
        let Some(p) = st.panes.get_mut(&pane) else {
            drop(st);
            return reply(&mut w, Err(format!("no pane {pane}")));
        };
        let client = Arc::new(Client { id, stream: w.try_clone()?, turn: Mutex::new(()) });
        let turn = client.turn();
        p.clients.push(client.clone());
        let (replay, program) = (p.ring.contents(), p.program.clone());
        // A full-screen program redraws on a size change: nudge it even if the size is the same.
        let (cols, rows) = (cols.max(2), rows.max(2));
        let _ = p.master.resize(size(cols, rows - 1));
        let _ = p.master.resize(size(cols, rows));
        p.size = (cols, rows);
        drop(st);
        let sent = reply(&mut w, Ok(Value::Null))
            .and_then(|_| if replay.is_empty() { Ok(()) } else { proto::write_frame(&mut w, proto::OUTPUT, &replay) })
            .and_then(|_| proto::write_frame(&mut w, proto::PROGRAM, program.as_bytes()));
        if sent.is_err() {
            // Before anyone else's turn: more output mustn't follow half a frame.
            let _ = client.stream.shutdown(std::net::Shutdown::Both);
        }
        drop(turn);
        if let Err(e) = sent {
            forget(shared, pane, &[client.id]);
            return Err(e);
        }
        client
    };
    let result = loop {
        let (kind, data) = match proto::read_frame(&mut r) {
            Ok(f) => f,
            Err(e) => break Err(e),
        };
        let mut st = lock(shared);
        let Some(p) = st.panes.get_mut(&pane) else { break Ok(()) };
        match kind {
            proto::INPUT => {
                p.typed = true;
                let w = p.writer.clone();
                drop(st);
                let _ = type_into(&w, &data);
            }
            proto::RESIZE => {
                if let Some((c, rw)) = proto::parse_resize(&data) {
                    if (c, rw) != p.size && c > 0 && rw > 0 {
                        let _ = p.master.resize(size(c, rw));
                        p.size = (c, rw);
                    }
                }
            }
            _ => {}
        }
    };
    // Detached (terminal closed) or the pane ended: forget this client.
    forget(shared, pane, &[client.id]);
    match result {
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => Ok(()),
        other => other,
    }
}

fn forget(shared: &Shared, pane: u32, clients: &[u64]) {
    if let Some(p) = lock(shared).panes.get_mut(&pane) {
        p.clients.retain(|c| !clients.contains(&c.id));
    }
}

fn size(cols: u16, rows: u16) -> PtySize {
    PtySize { rows, cols, pixel_width: 0, pixel_height: 0 }
}

// ── Panes ───────────────────────────────────────────────────────────────────────────

fn shell() -> String {
    std::env::var("NEODEXD_SHELL")
        .or_else(|_| std::env::var("SHELL"))
        .unwrap_or_else(|_| "/bin/zsh".into())
}

fn spawn_pane(shared: &Shared, st: &mut State, ws: &str, cwd: Option<&str>, run: Option<&str>) -> Result<u32, String> {
    let pair = native_pty_system().openpty(size(80, 24)).map_err(|e| e.to_string())?;
    let id = st.next_pane;
    let mut cmd = CommandBuilder::new(shell());
    cmd.arg("-l");
    let home = paths::home();
    let dir = cwd.map(PathBuf::from).filter(|d| d.is_dir()).unwrap_or(home);
    cmd.cwd(&dir);
    cmd.env("TERM", "xterm-256color");
    cmd.env("COLORTERM", "truecolor");
    cmd.env("TERM_PROGRAM", "neodex");
    cmd.env("NEODEX_PANE", id.to_string());
    cmd.env("NEODEX_WORKSPACE", ws);
    // Everything that can fail goes before the shell starts, so a failure leaves nothing running.
    let reader = pair.master.try_clone_reader().map_err(|e| e.to_string())?;
    let writer = Arc::new(Mutex::new(pair.master.take_writer().map_err(|e| e.to_string())?));
    let mut child = pair.slave.spawn_command(cmd).map_err(|e| e.to_string())?;
    drop(pair.slave);
    let mut killer = child.clone_killer();
    let pid = child.process_id();
    let reaped = Arc::new(AtomicBool::new(false));
    st.next_pane += 1;
    st.panes.insert(id, Pane {
        ws: ws.to_string(),
        master: pair.master,
        writer: writer.clone(),
        killer: child.clone_killer(),
        pid,
        ring: Ring(VecDeque::new()),
        clients: Vec::new(),
        size: (80, 24),
        started: Instant::now(),
        program: String::new(),
        typed: false,
        reaped: reaped.clone(),
    });

    // Output: into the replay buffer and to every attached terminal. Then the exit.
    let shared2 = shared.clone();
    let spawned = std::thread::Builder::new()
        .name(format!("pane-{id}"))
        .spawn(move || {
            let mut reader = reader;
            let mut buf = vec![0u8; 64 * 1024];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        let mut st = lock(&shared2);
                        // Closed on request. Read on: macOS keeps an exiting program around
                        // until its last output has been read.
                        let Some(p) = st.panes.get_mut(&id) else { continue };
                        p.ring.push(&buf[..n]);
                        // One that's exiting has no name left: still its output.
                        let in_front = p.master.process_group_leader().is_some_and(|g| Some(g as u32) != p.pid);
                        let program = p.foreground().unwrap_or_else(|| if in_front { p.program.clone() } else { String::new() });
                        let news = program != p.program;
                        p.program = program;
                        let program = p.program.clone();
                        let clients = p.clients.clone();
                        drop(st);
                        let mut stuck = Vec::new();
                        for c in &clients {
                            let _turn = c.turn();
                            let mut w = &c.stream;
                            let sent = if news { proto::write_frame(&mut w, proto::PROGRAM, program.as_bytes()) } else { Ok(()) };
                            if sent.and_then(|_| proto::write_frame(&mut w, proto::OUTPUT, &buf[..n])).is_err() {
                                // Ends its connection too (not just our copy), so the terminal
                                // sees it and attaches again rather than waiting forever.
                                let _ = c.stream.shutdown(std::net::Shutdown::Both);
                                stuck.push(c.id);
                            }
                        }
                        if !stuck.is_empty() {
                            forget(&shared2, id, &stuck);
                        }
                    }
                }
            }
            let code = child.wait().map(|s| s.exit_code() as i32).unwrap_or(-1);
            reaped.store(true, Ordering::SeqCst);
            pane_ended(&shared2, id, code);
        });
    if let Err(e) = spawned {
        // No thread to reap it: end the shell here.
        let _ = killer.kill();
        st.panes.remove(&id);
        return Err(e.to_string());
    }

    // A command to run: typed into the shell, which reads it once it's ready. On its own
    // thread: a long one fills the pty's input buffer, and blocking here, with the state lock
    // held, would stop every pane.
    if let Some(run) = run.filter(|r| !r.trim().is_empty()) {
        let text = format!("{run}\r");
        let typed = std::thread::Builder::new().name(format!("run-{id}")).spawn(move || {
            let _ = type_into(&writer, text.as_bytes());
        });
        if let Err(e) = typed {
            eprintln!("neodexd: pane {id}: couldn't type its command: {e}");
        }
    }
    Ok(id)
}

impl Pane {
    /// The program in front, unless that's the shell.
    fn foreground(&self) -> Option<String> {
        self.master.process_group_leader().filter(|&g| Some(g as u32) != self.pid).and_then(procinfo::name)
    }
}

/// A shell exited on its own: tell its terminals, take it out of its workspace. The last
/// pane ending ends the workspace (its saved copy goes too: you closed it). A shell that
/// never got going leaves the saved copy as it was, so it can be brought back once fixed.
fn pane_ended(shared: &Shared, id: u32, code: i32) {
    let mut st = lock(shared);
    let Some(p) = st.panes.remove(&id) else { return }; // killed on request: already handled
    let clients = p.clients.clone();
    std::thread::spawn(move || {
        for c in clients {
            let _turn = c.turn();
            c.end(code);
        }
    });
    let name = p.ws.clone();
    let started = p.typed || p.started.elapsed() >= STARTED_AFTER;
    let Some(ws) = st.workspaces.get_mut(&name) else { return };
    if layout::remove_pane(ws, id) {
        if started {
            save(&st, &name);
        }
    } else {
        st.workspaces.remove(&name);
        if started {
            let _ = std::fs::remove_file(paths::saved(&st.dir, &name));
        }
    }
}

fn end_pane(st: &mut State, id: u32) {
    if let Some(mut p) = st.panes.remove(&id) {
        let _ = p.killer.kill();
        // That's a hangup, which a shell can ignore; it would run on where nobody sees it.
        if let Some(pid) = p.pid {
            let reaped = p.reaped.clone();
            std::thread::spawn(move || {
                std::thread::sleep(KILL_AFTER);
                if !reaped.load(Ordering::SeqCst) {
                    // SAFETY: not reaped, so the pid is still this shell's.
                    unsafe { libc::kill(pid as i32, libc::SIGKILL) };
                }
            });
        }
        // The state lock is held, so no waiting: a client in the middle of a write just finds
        // the connection closed, and then no pane to attach to.
        for c in &p.clients {
            let _ = c.stream.set_write_timeout(Some(Duration::from_millis(50)));
            match c.turn.try_lock() {
                Ok(_turn) => c.end(-1),
                Err(_) => drop(c.stream.shutdown(std::net::Shutdown::Both)),
            }
        }
    }
}

/// Spawn a shell for every pane slot in `ws` (layout or saved workspace). All or nothing.
fn spawn_all(shared: &Shared, st: &mut State, name: &str, ws: &mut Workspace) -> Result<(), String> {
    let mut made = Vec::new();
    for tab in &mut ws.tabs {
        for (id, cwd, run) in layout::slots_mut(tab) {
            match spawn_pane(shared, st, name, cwd.as_deref(), run.as_deref()) {
                Ok(p) => {
                    *id = Some(p);
                    made.push(p);
                }
                Err(e) => {
                    for p in made {
                        end_pane(st, p);
                    }
                    return Err(format!("couldn't start a shell: {e}"));
                }
            }
        }
    }
    Ok(())
}

// ── Saving ──────────────────────────────────────────────────────────────────────────

/// Write a live workspace for resurrection: each pane's folder now, its command, no ids.
fn save(st: &State, name: &str) {
    let Some(ws) = st.workspaces.get(name) else { return };
    let mut ws = ws.clone();
    for tab in &mut ws.tabs {
        for (id, cwd, _run) in layout::slots_mut(tab) {
            if let Some(now) = id.and_then(|i| st.panes.get(&i)).and_then(|p| p.pid).and_then(|pid| procinfo::cwd(pid as i32)) {
                *cwd = Some(now);
            }
            *id = None;
        }
    }
    let path = paths::saved(&st.dir, name);
    let tmp = path.with_extension("json.tmp");
    let json = serde_json::to_vec_pretty(&ws).expect("workspaces serialize");
    let written = std::fs::write(&tmp, json)
        .and_then(|_| std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600)))
        .and_then(|_| std::fs::rename(&tmp, &path));
    if let Err(e) = written {
        eprintln!("neodexd: saving {name}: {e}");
    }
}

fn load_saved(dir: &Path, name: &str) -> Result<Workspace, String> {
    let text = std::fs::read_to_string(paths::saved(dir, name)).map_err(|_| format!("no saved workspace \"{name}\""))?;
    let ws: Workspace = serde_json::from_str(&text).map_err(|e| format!("saved workspace \"{name}\" is damaged: {e}"))?;
    layout::validate(&ws)?;
    Ok(ws)
}

/// The running workspace whose saved file `name` would share: macOS's file names ignore case.
fn running_as(st: &State, name: &str) -> Option<String> {
    st.workspaces.keys().find(|n| n.eq_ignore_ascii_case(name)).cloned()
}

fn saved_names(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(paths::saved_dir(dir))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| e.file_name().to_str()?.strip_suffix(".json").map(str::to_string))
        .filter(|n| layout::check_name(n).is_ok())
        .collect();
    names.sort();
    names
}

// ── Control requests ────────────────────────────────────────────────────────────────

fn control(mut r: BufReader<UnixStream>, mut w: UnixStream, shared: &Shared, stop: &AtomicBool, sock: &Path) -> io::Result<()> {
    reply(&mut w, Ok(Value::Null))?;
    let mut line = String::new();
    loop {
        line.clear();
        if r.read_line(&mut line)? == 0 {
            return Ok(());
        }
        let result = match serde_json::from_str::<Request>(&line) {
            Ok(Request::Stop) => {
                stop.store(true, Ordering::SeqCst);
                reply(&mut w, Ok(Value::Null))?;
                let _ = UnixStream::connect(sock); // wake the accept loop
                return Ok(());
            }
            Ok(req) => run(shared, req),
            Err(e) => Err(format!("bad request: {e}")),
        };
        reply(&mut w, result)?;
    }
}

fn run(shared: &Shared, req: Request) -> Result<Value, String> {
    if let Request::Input { pane, text } = req {
        // Written outside the state lock, and given a second at most: the write blocks while
        // the pane's program isn't reading, and the caller (the app) is waiting.
        let w = {
            let mut st = lock(shared);
            let p = st.panes.get_mut(&pane).ok_or(format!("no pane {pane}"))?;
            p.typed = true;
            p.writer.clone()
        };
        let stuck = || Err(format!("pane {pane} isn't reading its input"));
        if matches!(w.try_lock(), Err(std::sync::TryLockError::WouldBlock)) {
            return stuck(); // an earlier write is still waiting
        }
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send(type_into(&w, text.as_bytes()));
        });
        return match rx.recv_timeout(Duration::from_secs(1)) {
            Ok(r) => r.map(|_| Value::Null).map_err(|e| e.to_string()),
            Err(_) => stuck(), // it goes in once the program reads again
        };
    }
    let mut st = lock(shared);
    let st = &mut *st;
    match req {
        Request::List => {
            let mut out: Vec<Summary> = st
                .workspaces
                .iter()
                .map(|(name, ws)| {
                    let ids = layout::pane_ids(ws);
                    Summary {
                        name: name.clone(),
                        live: true,
                        tabs: ws.tabs.len(),
                        panes: ids.len(),
                        attached: ids.iter().filter_map(|i| st.panes.get(i)).map(|p| p.clients.len()).sum(),
                    }
                })
                .collect();
            for name in saved_names(&st.dir) {
                if !st.workspaces.contains_key(&name) {
                    let ws = load_saved(&st.dir, &name).ok();
                    let (tabs, panes) = ws.map(|mut w| (w.tabs.len(), w.tabs.iter_mut().map(|t| layout::slots_mut(t).len()).sum())).unwrap_or((0, 0));
                    out.push(Summary { name, live: false, tabs, panes, attached: 0 });
                }
            }
            Ok(json!(out))
        }
        Request::Create { name, layout: ws, cwd } => {
            layout::check_name(&name)?;
            if st.workspaces.contains_key(&name) {
                return Err(format!("workspace \"{name}\" is already running"));
            }
            if paths::saved(&st.dir, &name).exists() {
                return Err(format!("a saved workspace is called \"{name}\": resurrect or forget it first"));
            }
            let mut ws = match ws {
                Some(ws) => {
                    layout::validate(&ws)?;
                    ws
                }
                None => Workspace {
                    tabs: vec![layout::Tab { name: "tab 1".into(), color: None, root: layout::Node { cwd, ..Default::default() }, floating: vec![] }],
                    active: 0,
                },
            };
            spawn_all(shared, st, &name, &mut ws)?;
            st.workspaces.insert(name.clone(), ws.clone());
            save(st, &name);
            Ok(json!(ws))
        }
        Request::Get { name } => st.workspaces.get(&name).map(|w| json!(w)).ok_or(format!("no workspace \"{name}\" running")),
        Request::SetLayout { name, workspace } => {
            if !st.workspaces.contains_key(&name) {
                return Err(format!("no workspace \"{name}\" running"));
            }
            layout::validate(&workspace)?;
            let ids = layout::pane_ids(&workspace);
            let mut seen = std::collections::HashSet::new();
            for id in &ids {
                if !seen.insert(*id) {
                    return Err(format!("pane {id} is in the layout twice"));
                }
                if st.panes.get(id).map(|p| p.ws.as_str()) != Some(name.as_str()) {
                    return Err(format!("pane {id} isn't a live pane of \"{name}\""));
                }
            }
            if ids.is_empty() {
                return Err("a layout needs at least one live pane".into());
            }
            // A live pane left out would keep running unseen and unsaved: end it with
            // kill_pane instead.
            if let Some(id) = st.panes.iter().find(|(id, p)| p.ws == name && !seen.contains(*id)).map(|(id, _)| *id) {
                let had = st.workspaces.get(&name).is_some_and(|w| layout::pane_ids(w).contains(&id));
                if had {
                    return Err(format!("pane {id} is missing from the layout (close it with kill_pane)"));
                }
            }
            st.workspaces.insert(name.clone(), workspace);
            save(st, &name);
            Ok(Value::Null)
        }
        Request::Spawn { name, cwd, run } => {
            if !st.workspaces.contains_key(&name) {
                return Err(format!("no workspace \"{name}\" running"));
            }
            layout::check_run(run.as_deref().unwrap_or(""))?;
            spawn_pane(shared, st, &name, cwd.as_deref(), run.as_deref()).map(|id| json!(id))
        }
        Request::KillPane { pane } => {
            let name = st.panes.get(&pane).map(|p| p.ws.clone()).ok_or(format!("no pane {pane}"))?;
            end_pane(st, pane);
            if let Some(ws) = st.workspaces.get_mut(&name) {
                if layout::remove_pane(ws, pane) {
                    save(st, &name);
                } else {
                    st.workspaces.remove(&name);
                    let _ = std::fs::remove_file(paths::saved(&st.dir, &name));
                }
            }
            Ok(Value::Null)
        }
        Request::Kill { name } => {
            let ws = st.workspaces.get(&name).cloned().ok_or(format!("no workspace \"{name}\" running"))?;
            save(st, &name);
            for id in layout::pane_ids(&ws) {
                end_pane(st, id);
            }
            // Panes spawned but never put in the layout.
            let strays: Vec<u32> = st.panes.iter().filter(|(_, p)| p.ws == name).map(|(id, _)| *id).collect();
            for id in strays {
                end_pane(st, id);
            }
            st.workspaces.remove(&name);
            Ok(Value::Null)
        }
        Request::Resurrect { name } => {
            if let Some(n) = running_as(st, &name) {
                return Err(format!("workspace \"{n}\" is already running"));
            }
            layout::check_name(&name)?;
            let mut ws = load_saved(&st.dir, &name)?;
            spawn_all(shared, st, &name, &mut ws)?;
            st.workspaces.insert(name.clone(), ws.clone());
            save(st, &name);
            Ok(json!(ws))
        }
        Request::Forget { name } => {
            layout::check_name(&name)?;
            if let Some(n) = running_as(st, &name) {
                return Err(format!("workspace \"{n}\" is running: kill it first"));
            }
            std::fs::remove_file(paths::saved(&st.dir, &name)).map_err(|_| format!("no saved workspace \"{name}\""))?;
            Ok(Value::Null)
        }
        Request::Rename { name, to } => {
            layout::check_name(&name)?;
            layout::check_name(&to)?;
            if running_as(st, &to).is_some() || paths::saved(&st.dir, &to).exists() {
                return Err(format!("\"{to}\" is taken"));
            }
            let live = st.workspaces.remove(&name);
            let saved = paths::saved(&st.dir, &name);
            if live.is_none() && !saved.exists() {
                return Err(format!("no workspace \"{name}\""));
            }
            if saved.exists() {
                if let Err(e) = std::fs::rename(&saved, paths::saved(&st.dir, &to)) {
                    if let Some(ws) = live {
                        st.workspaces.insert(name, ws); // still running under its old name
                    }
                    return Err(e.to_string());
                }
            }
            if let Some(ws) = live {
                for p in st.panes.values_mut().filter(|p| p.ws == name) {
                    p.ws = to.clone();
                }
                st.workspaces.insert(to.clone(), ws);
                save(st, &to);
            }
            Ok(Value::Null)
        }
        Request::PaneInfo { pane } => {
            let p = st.panes.get(&pane).ok_or(format!("no pane {pane}"))?;
            let cwd = p.pid.and_then(|pid| procinfo::cwd(pid as i32));
            Ok(json!(PaneInfo { cwd, program: p.foreground() }))
        }
        Request::Input { .. } => unreachable!("handled above"),
        Request::Stop => unreachable!("handled by the connection"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replay_keeps_the_last_megabyte() {
        let mut r = Ring(VecDeque::new());
        r.push(b"abc");
        r.push(&vec![b'x'; REPLAY_BYTES]);
        r.push(b"end");
        let c = r.contents();
        assert_eq!(c.len(), REPLAY_BYTES);
        assert!(c.ends_with(b"xend"));
    }
}

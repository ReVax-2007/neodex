//! Terminal sessions: one pseudo-terminal per tab/pane, running the user's login shell.
//! Output is streamed to the UI as raw bytes over a Tauri Channel (no JSON re-encoding).

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::Mutex;

use portable_pty::{native_pty_system, Child, CommandBuilder, MasterPty, PtySize};
use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System, UpdateKind};
use tauri::ipc::{Channel, InvokeResponseBody};
use tauri::{AppHandle, Emitter, Manager, State};

use crate::StartDir;

struct Session {
    pid: Option<u32>,
    master: Box<dyn MasterPty + Send>,
    /// Input queue drained by the session's writer thread. A write to the PTY blocks while
    /// the foreground program isn't reading (e.g. a big paste during `sleep`), so it must
    /// never happen on the main thread or under the sessions lock.
    input: Sender<Vec<u8>>,
    child: Box<dyn Child + Send + Sync>,
}

/// Set by the UI while a file tab has unsaved edits: the last shell exiting then
/// doesn't quit neoDEX, and ⌘Q / closing the window ask the UI first.
#[derive(Default)]
pub struct Unsaved(AtomicBool);

impl Unsaved {
    pub fn get(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
    pub fn set(&self, unsaved: bool) {
        self.0.store(unsaved, Ordering::Relaxed);
    }
}

#[tauri::command]
pub fn set_unsaved(state: State<'_, Unsaved>, unsaved: bool) {
    state.set(unsaved);
}

#[derive(Default)]
pub struct Sessions {
    next_id: AtomicU32,
    map: Mutex<HashMap<u32, Session>>,
    /// Used only to look up shells' working directories.
    procs: Mutex<Option<System>>,
}

fn size(cols: u16, rows: u16) -> PtySize {
    PtySize {
        rows,
        cols,
        pixel_width: 0,
        pixel_height: 0,
    }
}

/// The zsh integration script, installed as `<app data>/shell-integration/zsh/.zshenv`.
const ZSHENV: &str = include_str!("../shell-integration/zshenv.zsh");

/// Inject the integration when the shell is zsh, unless `NEODEX_SHELL_INTEGRATION=0`.
fn wants_zsh_integration(shell: &str, opt_out: Option<&str>) -> bool {
    let is_zsh = Path::new(shell).file_name().is_some_and(|n| n == "zsh");
    is_zsh && opt_out.is_none_or(|v| v.trim() != "0")
}

/// Write the integration's `.zshenv` under `base` (only when it changed) and return the
/// folder to use as ZDOTDIR.
fn install_zsh_integration(base: &Path) -> std::io::Result<PathBuf> {
    let dir = base.join("shell-integration").join("zsh");
    std::fs::create_dir_all(&dir)?;
    let file = dir.join(".zshenv");
    if std::fs::read_to_string(&file).ok().as_deref() != Some(ZSHENV) {
        // Write and rename, so a shell starting meanwhile never reads half a file.
        let tmp = dir.join(format!(".zshenv.{}.tmp", std::process::id()));
        std::fs::write(&tmp, ZSHENV)?;
        std::fs::rename(&tmp, &file)?;
    }
    Ok(dir)
}

#[tauri::command]
pub fn pty_spawn(
    app: AppHandle,
    sessions: State<'_, Sessions>,
    cols: u16,
    rows: u16,
    cwd: Option<String>,
    pane: Option<u32>,
    on_data: Channel<InvokeResponseBody>,
) -> Result<u32, String> {
    let pair = native_pty_system()
        .openpty(size(cols, rows))
        .map_err(|e| e.to_string())?;

    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
    let mut cmd = CommandBuilder::new(&shell);
    cmd.arg("-l");
    cmd.env("TERM", "xterm-256color");
    cmd.env("COLORTERM", "truecolor");
    cmd.env("TERM_PROGRAM", "neodex");
    // For the `neodex` CLI run inside this shell: which pane it is, and where to reach the app.
    if let Some(pane) = pane {
        cmd.env("NEODEX_PANE", pane.to_string());
    }
    cmd.env("NEODEX_PORT", crate::approvals::port().to_string());
    // zsh: load neoDEX's prompt hooks (cwd, prompt and command markers) before the user's own
    // config, without touching their dotfiles. Other shells start untouched.
    let opt_out = std::env::var("NEODEX_SHELL_INTEGRATION").ok();
    if wants_zsh_integration(&shell, opt_out.as_deref()) {
        let dir = app
            .path()
            .app_data_dir()
            .map_err(|e| e.to_string())
            .and_then(|d| install_zsh_integration(&d).map_err(|e| e.to_string()));
        match dir {
            Ok(dir) => {
                // The integration's .zshenv puts this back (or unsets ZDOTDIR when it wasn't set).
                match std::env::var_os("ZDOTDIR") {
                    Some(orig) => cmd.env("NEODEX_ZDOTDIR", orig),
                    None => cmd.env_remove("NEODEX_ZDOTDIR"),
                }
                cmd.env("ZDOTDIR", dir);
            }
            Err(e) => eprintln!("neoDEX: zsh integration unavailable: {e}"),
        }
    }
    // New sessions open where neoDEX was launched, or in `cwd` when the UI asks.
    cmd.cwd(
        cwd.map(std::path::PathBuf::from)
            .unwrap_or_else(|| app.state::<StartDir>().0.clone()),
    );

    let child = pair.slave.spawn_command(cmd).map_err(|e| e.to_string())?;
    // Drop our copy of the slave so the reader sees EOF when the shell exits.
    drop(pair.slave);
    let pid = child.process_id();

    let mut reader = pair.master.try_clone_reader().map_err(|e| e.to_string())?;
    let mut writer = pair.master.take_writer().map_err(|e| e.to_string())?;
    let id = sessions.next_id.fetch_add(1, Ordering::Relaxed);
    let (input, queued) = channel::<Vec<u8>>();
    // Ends when the session is removed (sender dropped) or the PTY closes.
    std::thread::Builder::new()
        .name(format!("pty-{id}-in"))
        .spawn(move || {
            for data in queued {
                if writer.write_all(&data).is_err() {
                    break;
                }
            }
        })
        .map_err(|e| e.to_string())?;
    sessions.map.lock().unwrap().insert(
        id,
        Session {
            pid,
            master: pair.master,
            input,
            child,
        },
    );

    std::thread::Builder::new()
        .name(format!("pty-{id}"))
        .spawn(move || {
            let mut buf = [0u8; 64 * 1024];
            loop {
                match reader.read(&mut buf) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        if on_data
                            .send(InvokeResponseBody::Raw(buf[..n].to_vec()))
                            .is_err()
                        {
                            break;
                        }
                    }
                }
            }
            // The shell exited on its own (`exit`, Ctrl-D): reap it, and quit neoDEX if it was
            // the last one. Sessions killed by the UI were already removed by `pty_kill`.
            let (removed, none_left) = {
                let sessions = app.state::<Sessions>();
                let mut map = sessions.map.lock().unwrap();
                let removed = map.remove(&id);
                (removed, map.is_empty())
            };
            if let Some(mut s) = removed {
                let _ = s.child.wait();
                let _ = app.emit("pty-exit", id);
                if none_left && !app.state::<Unsaved>().get() {
                    app.exit(0);
                }
            }
        })
        .map_err(|e| e.to_string())?;

    Ok(id)
}

#[tauri::command]
pub fn pty_write(sessions: State<'_, Sessions>, id: u32, data: String) -> Result<(), String> {
    let map = sessions.map.lock().unwrap();
    let s = map.get(&id).ok_or("no such session")?;
    s.input
        .send(data.into_bytes())
        .map_err(|_| "session closed".to_string())
}

/// Process group in the foreground of the session's terminal, when it isn't the shell
/// itself (vim, less, an agent…).
fn foreground(s: &Session) -> Option<u32> {
    #[cfg(unix)]
    {
        match (s.master.process_group_leader(), s.pid) {
            (Some(fg), Some(shell)) if fg as u32 != shell => Some(fg as u32),
            _ => None,
        }
    }
    #[cfg(not(unix))]
    {
        let _ = s;
        None
    }
}

/// True while a program other than the shell is in the foreground, so the UI doesn't
/// type a `cd` into it.
#[tauri::command]
pub fn pty_busy(sessions: State<'_, Sessions>, id: u32) -> Result<bool, String> {
    let map = sessions.map.lock().unwrap();
    Ok(foreground(map.get(&id).ok_or("no such session")?).is_some())
}

/// The session's state for tab badges: shell cwd, and the foreground program's name
/// (None at the prompt).
#[derive(serde::Serialize)]
pub struct PtyState {
    cwd: Option<String>,
    program: Option<String>,
}

#[tauri::command]
pub fn pty_state(sessions: State<'_, Sessions>, id: u32) -> Option<PtyState> {
    let (shell, fg) = {
        let map = sessions.map.lock().unwrap();
        let s = map.get(&id)?;
        (s.pid, foreground(s))
    };
    let mut guard = sessions.procs.lock().unwrap();
    if guard.is_none() {
        *guard = System::new().ok();
    }
    let sys = guard.as_mut()?;
    let pids: Vec<Pid> = shell.into_iter().chain(fg).map(Pid::from_u32).collect();
    sys.refresh_processes_specifics(
        ProcessesToUpdate::Some(&pids),
        true,
        ProcessRefreshKind::nothing().with_cwd(UpdateKind::Always),
    );
    let cwd = shell.and_then(|p| {
        sys.process(Pid::from_u32(p))?
            .cwd()
            .map(|c| c.to_string_lossy().into_owned())
    });
    let program = fg.map(|p| {
        sys.process(Pid::from_u32(p))
            .map(|pr| pr.name().to_string_lossy().into_owned())
            .unwrap_or_else(|| "program".into())
    });
    Some(PtyState { cwd, program })
}

#[tauri::command]
pub fn pty_resize(
    sessions: State<'_, Sessions>,
    id: u32,
    cols: u16,
    rows: u16,
) -> Result<(), String> {
    let map = sessions.map.lock().unwrap();
    let s = map.get(&id).ok_or("no such session")?;
    s.master.resize(size(cols, rows)).map_err(|e| e.to_string())
}

#[tauri::command]
pub fn pty_kill(sessions: State<'_, Sessions>, id: u32) -> Result<(), String> {
    let mut s = sessions
        .map
        .lock()
        .unwrap()
        .remove(&id)
        .ok_or("no such session")?;
    s.child.kill().map_err(|e| e.to_string())?;
    std::thread::spawn(move || s.child.wait());
    Ok(())
}

/// Current working directory of the session's shell (read from the OS, no shell config needed).
#[tauri::command]
pub fn pty_cwd(sessions: State<'_, Sessions>, id: u32) -> Option<String> {
    let pid = Pid::from_u32(sessions.map.lock().unwrap().get(&id)?.pid?);
    let mut guard = sessions.procs.lock().unwrap();
    if guard.is_none() {
        *guard = System::new().ok();
    }
    let sys = guard.as_mut()?;
    sys.refresh_processes_specifics(
        ProcessesToUpdate::Some(&[pid]),
        true,
        ProcessRefreshKind::nothing().with_cwd(UpdateKind::Always),
    );
    Some(sys.process(pid)?.cwd()?.to_string_lossy().into_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command;

    #[test]
    fn integration_only_for_zsh_unless_opted_out() {
        assert!(wants_zsh_integration("/bin/zsh", None));
        assert!(wants_zsh_integration("/opt/homebrew/bin/zsh", Some("1")));
        assert!(!wants_zsh_integration("/bin/zsh", Some("0")));
        assert!(!wants_zsh_integration("/bin/bash", None));
        assert!(!wants_zsh_integration("/usr/local/bin/fish", None));
        assert!(!wants_zsh_integration("/bin/zsh-wrapper", None));
    }

    #[test]
    fn integration_script_restores_zdotdir_and_hooks_prompts() {
        // Restores ZDOTDIR before sourcing the user's .zshenv, and only adds hooks interactively.
        let restore = ZSHENV.find("ZDOTDIR=$NEODEX_ZDOTDIR").unwrap();
        let unset = ZSHENV.find("builtin unset ZDOTDIR").unwrap();
        let source = ZSHENV.find("builtin source").unwrap();
        assert!(restore < source && unset < source);
        assert!(ZSHENV.contains("[[ -o interactive"));
        for needle in ["add-zsh-hook precmd", "add-zsh-hook preexec", "]133;A", "]133;C", "]133;D;", "]7;file://"] {
            assert!(ZSHENV.contains(needle), "missing {needle}");
        }
    }

    fn scratch(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("neodex-pty-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn install_writes_once_and_returns_zdotdir() {
        let base = scratch("install");
        let dir = install_zsh_integration(&base).unwrap();
        assert_eq!(dir, base.join("shell-integration/zsh"));
        assert_eq!(std::fs::read_to_string(dir.join(".zshenv")).unwrap(), ZSHENV);
        install_zsh_integration(&base).unwrap(); // unchanged: no rewrite, no error
        let _ = std::fs::remove_dir_all(&base);
    }

    /// Runs the real script in zsh against a throwaway HOME: the user's files still load,
    /// ZDOTDIR is restored, and the hooks emit OSC 7 (URL-encoded) and OSC 133.
    #[test]
    fn zsh_runs_integration_and_user_config() {
        if !Path::new("/bin/zsh").exists() {
            return;
        }
        let base = scratch("zsh");
        let home = base.join("home dir");
        let zdot = base.join("my zdot");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&zdot).unwrap();
        std::fs::write(zdot.join(".zshenv"), "export FROM_ZSHENV=1\n").unwrap();
        std::fs::write(zdot.join(".zshrc"), "alias neodex_test_alias='echo hi'\nPS1='> '\n").unwrap();
        let dir = install_zsh_integration(&base).unwrap();
        let run = |orig: Option<&Path>, input: &str| {
            let mut c = Command::new("/bin/zsh");
            c.args(["-l", "-i"])
                .env("HOME", &home)
                .env("ZDOTDIR", &dir)
                .env_remove("NEODEX_SHELL_INTEGRATION")
                .current_dir(&home)
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::piped());
            match orig {
                Some(o) => c.env("NEODEX_ZDOTDIR", o),
                None => c.env_remove("NEODEX_ZDOTDIR"),
            };
            let mut child = c.spawn().unwrap();
            child.stdin.take().unwrap().write_all(input.as_bytes()).unwrap();
            let out = child.wait_with_output().unwrap();
            String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr)
        };

        let out = run(
            Some(&zdot),
            "print -r -- \"Z=$ZDOTDIR E=$FROM_ZSHENV\"; whence -w neodex_test_alias\nfalse\nexit\n",
        );
        assert!(out.contains(&format!("Z={} E=1", zdot.display())), "{out}");
        assert!(out.contains("neodex_test_alias: alias"), "{out}");
        assert!(out.contains("\x1b]133;A\x07"), "{out}");
        assert!(out.contains("\x1b]133;C\x07"), "{out}");
        assert!(out.contains("\x1b]133;D;1\x07"), "{out}");
        assert!(out.contains("/home%20dir\x07"), "{out}");
        assert!(out.contains("\x1b]7;file://"), "{out}");

        // ZDOTDIR wasn't set: it's unset again, so zsh reads the user's files from $HOME.
        std::fs::write(home.join(".zshrc"), "alias home_alias=ls\n").unwrap();
        let out = run(None, "print -r -- \"Z=${ZDOTDIR-unset}\"; whence -w home_alias\nexit\n");
        assert!(out.contains("Z=unset"), "{out}");
        assert!(out.contains("home_alias: alias"), "{out}");
        let _ = std::fs::remove_dir_all(&base);
    }
}

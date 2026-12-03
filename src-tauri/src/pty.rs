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

/// Shell integration scripts, installed under `<app data>/shell-integration/`.
const ZSHENV: &str = include_str!("../shell-integration/zshenv.zsh");
const BASH_RC: &str = include_str!("../shell-integration/bash.bash");
const FISH_CONF: &str = include_str!("../shell-integration/fish.fish");

/// Shells neoDEX has prompt hooks for (cwd, prompt and command markers).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ShellKind {
    Zsh,
    Bash,
    Fish,
}

/// The integration to inject for `shell`, judged by its file name, unless
/// `NEODEX_SHELL_INTEGRATION=0`.
fn integration_for(shell: &str, opt_out: Option<&str>) -> Option<ShellKind> {
    if opt_out.is_some_and(|v| v.trim() == "0") {
        return None;
    }
    match Path::new(shell).file_name()?.to_str()? {
        "zsh" => Some(ShellKind::Zsh),
        "bash" => Some(ShellKind::Bash),
        "fish" => Some(ShellKind::Fish),
        _ => None,
    }
}

/// Write `contents` to `file` only when it differs, creating its folder. Written to a temp
/// file and renamed, so a shell starting meanwhile never reads half a file.
fn write_if_changed(file: &Path, contents: &str) -> std::io::Result<()> {
    if std::fs::read_to_string(file).ok().as_deref() == Some(contents) {
        return Ok(());
    }
    let dir = file.parent().expect("integration files live in a folder");
    std::fs::create_dir_all(dir)?;
    let name = file.file_name().unwrap_or_default().to_string_lossy();
    let tmp = dir.join(format!(".{name}.{}.tmp", std::process::id()));
    std::fs::write(&tmp, contents)?;
    std::fs::rename(&tmp, file)
}

/// Install `kind`'s script under `base` and return the path the shell is pointed at:
/// zsh, the folder to use as ZDOTDIR; bash, the file for `--rcfile`; fish, the folder to put
/// in front of XDG_DATA_DIRS (fish reads `fish/vendor_conf.d/*.fish` from each).
fn install_integration(kind: ShellKind, base: &Path) -> std::io::Result<PathBuf> {
    let root = base.join("shell-integration");
    match kind {
        ShellKind::Zsh => {
            let dir = root.join("zsh");
            write_if_changed(&dir.join(".zshenv"), ZSHENV)?;
            Ok(dir)
        }
        ShellKind::Bash => {
            let file = root.join("bash").join("neodex.bash");
            write_if_changed(&file, BASH_RC)?;
            Ok(file)
        }
        ShellKind::Fish => {
            let dir = root.join("fish");
            write_if_changed(
                &dir.join("fish/vendor_conf.d/neodex-integration.fish"),
                FISH_CONF,
            )?;
            Ok(dir)
        }
    }
}

/// Where fish looks for data when XDG_DATA_DIRS is unset; kept after neoDEX's own folder.
const XDG_DATA_DIRS_DEFAULT: &str = "/usr/local/share:/usr/share";

/// Point `cmd` at the installed integration. Returns false when the shell should still be
/// started with `-l` (bash's integration reads the login files itself).
fn apply_integration(cmd: &mut CommandBuilder, kind: ShellKind, path: &Path) -> bool {
    match kind {
        ShellKind::Zsh => {
            // The integration's .zshenv puts this back (or unsets ZDOTDIR when it wasn't set).
            match std::env::var_os("ZDOTDIR") {
                Some(orig) => cmd.env("NEODEX_ZDOTDIR", orig),
                None => cmd.env_remove("NEODEX_ZDOTDIR"),
            }
            cmd.env("ZDOTDIR", path);
            true
        }
        ShellKind::Bash => {
            // A login shell ignores --rcfile, so the script reads the login files itself.
            cmd.arg("--rcfile");
            cmd.arg(path);
            cmd.arg("-i");
            false
        }
        ShellKind::Fish => {
            // The script puts this back (or unsets XDG_DATA_DIRS when it wasn't set).
            let orig = std::env::var("XDG_DATA_DIRS").ok();
            let rest = match &orig {
                Some(o) => {
                    cmd.env("NEODEX_XDG_DATA_DIRS", o);
                    o.as_str()
                }
                None => {
                    cmd.env_remove("NEODEX_XDG_DATA_DIRS");
                    XDG_DATA_DIRS_DEFAULT
                }
            };
            let mut dirs = path.as_os_str().to_owned();
            if !rest.is_empty() {
                dirs.push(":");
                dirs.push(rest);
            }
            cmd.env("XDG_DATA_DIRS", dirs);
            true
        }
    }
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
    cmd.env("TERM", "xterm-256color");
    cmd.env("COLORTERM", "truecolor");
    cmd.env("TERM_PROGRAM", "neodex");
    // For the `neodex` CLI run inside this shell: which pane it is, and where to reach the app.
    if let Some(pane) = pane {
        cmd.env("NEODEX_PANE", pane.to_string());
    }
    cmd.env("NEODEX_PORT", crate::approvals::port().to_string());
    // zsh, bash and fish: load neoDEX's prompt hooks (cwd, prompt and command markers)
    // alongside the user's own config, without touching their dotfiles. Other shells start
    // untouched.
    let opt_out = std::env::var("NEODEX_SHELL_INTEGRATION").ok();
    let mut login = true;
    if let Some(kind) = integration_for(&shell, opt_out.as_deref()) {
        let installed = app
            .path()
            .app_data_dir()
            .map_err(|e| e.to_string())
            .and_then(|d| install_integration(kind, &d).map_err(|e| e.to_string()));
        match installed {
            Ok(path) => login = apply_integration(&mut cmd, kind, &path),
            Err(e) => eprintln!("neoDEX: {kind:?} integration unavailable: {e}"),
        }
    }
    if login {
        cmd.arg("-l");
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
    fn integration_by_shell_name_unless_opted_out() {
        use ShellKind::*;
        assert_eq!(integration_for("/bin/zsh", None), Some(Zsh));
        assert_eq!(integration_for("/opt/homebrew/bin/zsh", Some("1")), Some(Zsh));
        assert_eq!(integration_for("/bin/bash", None), Some(Bash));
        assert_eq!(integration_for("/opt/homebrew/bin/fish", None), Some(Fish));
        assert_eq!(integration_for("/bin/zsh", Some("0")), None);
        assert_eq!(integration_for("/bin/bash", Some(" 0 ")), None);
        assert_eq!(integration_for("/usr/local/bin/fish", Some("0")), None);
        assert_eq!(integration_for("/bin/zsh-wrapper", None), None);
        assert_eq!(integration_for("/bin/sh", None), None);
        assert_eq!(integration_for("/usr/bin/nu", None), None);
    }

    #[test]
    fn bash_script_loads_login_files_then_hooks() {
        let profile = BASH_RC.find(". /etc/profile").unwrap();
        let user = BASH_RC.find(". ~/.bash_profile").unwrap();
        let hooks = BASH_RC.find("if [[ $- == *i*").unwrap();
        assert!(profile < user && user < hooks);
        for needle in ["PS0+=", "trap '_neodex_preexec' DEBUG", "PROMPT_COMMAND=(", "]133;A", "]133;C", "]133;D;", "]7;file://"] {
            assert!(BASH_RC.contains(needle), "missing {needle}");
        }
    }

    #[test]
    fn fish_script_restores_xdg_and_hooks_events() {
        let restore = FISH_CONF.find("set -gx XDG_DATA_DIRS $NEODEX_XDG_DATA_DIRS").unwrap();
        let hooks = FISH_CONF.find("status is-interactive").unwrap();
        assert!(restore < hooks);
        assert!(FISH_CONF.contains("set -e -g XDG_DATA_DIRS"));
        for needle in ["--on-event fish_prompt", "--on-event fish_preexec", "--on-event fish_postexec", "]133;A", "]133;C", "]133;D;", "]7;file://", "--style=url"] {
            assert!(FISH_CONF.contains(needle), "missing {needle}");
        }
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
    fn install_writes_once_and_returns_paths() {
        let base = scratch("install");
        let dir = install_integration(ShellKind::Zsh, &base).unwrap();
        assert_eq!(dir, base.join("shell-integration/zsh"));
        assert_eq!(std::fs::read_to_string(dir.join(".zshenv")).unwrap(), ZSHENV);
        install_integration(ShellKind::Zsh, &base).unwrap(); // unchanged: no rewrite, no error

        let rc = install_integration(ShellKind::Bash, &base).unwrap();
        assert_eq!(rc, base.join("shell-integration/bash/neodex.bash"));
        assert_eq!(std::fs::read_to_string(&rc).unwrap(), BASH_RC);

        let data = install_integration(ShellKind::Fish, &base).unwrap();
        assert_eq!(data, base.join("shell-integration/fish"));
        let conf = data.join("fish/vendor_conf.d/neodex-integration.fish");
        assert_eq!(std::fs::read_to_string(conf).unwrap(), FISH_CONF);

        // A stale script is replaced, and no temp files are left behind.
        std::fs::write(&rc, "old").unwrap();
        install_integration(ShellKind::Bash, &base).unwrap();
        assert_eq!(std::fs::read_to_string(&rc).unwrap(), BASH_RC);
        let names: Vec<_> = std::fs::read_dir(rc.parent().unwrap())
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        assert_eq!(names, ["neodex.bash"]);
        let _ = std::fs::remove_dir_all(&base);
    }

    /// Runs the real script in each bash found against a throwaway HOME: the login files
    /// load (and with them PROMPT_COMMAND and aliases), and the hooks emit OSC 7 and 133,
    /// with exit statuses, without changing `$?`.
    #[test]
    fn bash_runs_integration_and_user_config() {
        let bashes: Vec<&str> = ["/bin/bash", "/opt/homebrew/bin/bash", "/usr/local/bin/bash"]
            .into_iter()
            .filter(|b| Path::new(b).exists())
            .collect();
        for bash in bashes {
            let base = scratch(&format!("bash-{}", bash.replace('/', "_")));
            let home = base.join("home dir é");
            std::fs::create_dir_all(&home).unwrap();
            std::fs::write(
                home.join(".bash_profile"),
                "export FROM_PROFILE=1\nPROMPT_COMMAND='echo PC_RAN'\nalias neodex_test_alias='echo hi'\nPS1='> '\n",
            )
            .unwrap();
            let rc = install_integration(ShellKind::Bash, &base).unwrap();
            let mut child = Command::new(bash)
                .arg("--rcfile")
                .arg(&rc)
                .arg("-i")
                .env("HOME", &home)
                .env_remove("NEODEX_SHELL_INTEGRATION")
                .env_remove("PROMPT_COMMAND")
                .current_dir(&home)
                .stdin(std::process::Stdio::piped())
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::piped())
                .spawn()
                .unwrap();
            child
                .stdin
                .take()
                .unwrap()
                .write_all(b"echo \"P=$FROM_PROFILE\"; type neodex_test_alias\nfalse\necho \"rc=$?\"\n\nexit\n")
                .unwrap();
            let out = child.wait_with_output().unwrap();
            let out = String::from_utf8_lossy(&out.stdout).into_owned()
                + &String::from_utf8_lossy(&out.stderr);
            assert!(out.contains("P=1"), "{bash}: {out}");
            assert!(out.contains("neodex_test_alias is aliased"), "{bash}: {out}");
            assert!(out.contains("PC_RAN"), "{bash}: {out}");
            assert!(out.contains("rc=1"), "{bash}: {out}");
            assert!(out.contains("\x1b]133;A\x07"), "{bash}: {out}");
            assert!(out.contains("\x1b]133;C\x07"), "{bash}: {out}");
            assert!(out.contains("\x1b]133;D;1\x07"), "{bash}: {out}");
            assert!(out.contains("\x1b]133;D;0\x07"), "{bash}: {out}");
            assert!(out.contains("\x1b]7;file://"), "{bash}: {out}");
            assert!(out.contains("/home%20dir%20%C3%A9\x07"), "{bash}: {out}");
            // One C per command line run (echo, false, echo, exit); the empty line runs nothing.
            assert_eq!(out.matches("\x1b]133;C\x07").count(), 4, "{bash}: {out}");
            // Your PROMPT_COMMAND runs between neoDEX's status report and its prompt mark.
            let d = out.find("\x1b]133;D;1\x07").unwrap();
            let pc = d + out[d..].find("PC_RAN").unwrap();
            assert!(out[pc..].contains("\x1b]133;A\x07"), "{bash}: {out}");
            let _ = std::fs::remove_dir_all(&base);
        }
    }

    /// fish isn't always installed: when it is, run the real script through XDG_DATA_DIRS.
    #[test]
    fn fish_runs_integration() {
        let Some(fish) = ["/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
            .into_iter()
            .find(|f| Path::new(f).exists())
        else {
            return;
        };
        let base = scratch("fish");
        let home = base.join("home dir");
        std::fs::create_dir_all(&home).unwrap();
        let data = install_integration(ShellKind::Fish, &base).unwrap();
        let out = Command::new(fish)
            .args(["-i", "-c", "echo \"X=$XDG_DATA_DIRS\"; functions -q __neodex_prompt; and echo hooked"])
            .env("HOME", &home)
            .env("XDG_CONFIG_HOME", home.join(".config"))
            .env("XDG_DATA_DIRS", format!("{}:/orig/share", data.display()))
            .env("NEODEX_XDG_DATA_DIRS", "/orig/share")
            .env_remove("NEODEX_SHELL_INTEGRATION")
            .current_dir(&home)
            .output()
            .unwrap();
        let out = String::from_utf8_lossy(&out.stdout).into_owned();
        assert!(out.contains("X=/orig/share"), "{out}");
        assert!(out.contains("hooked"), "{out}");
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
        let dir = install_integration(ShellKind::Zsh, &base).unwrap();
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

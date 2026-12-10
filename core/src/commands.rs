//! The Commands panel's lists: the login shell's aliases and the most used commands from its history.

use serde::Serialize;
use std::collections::HashMap;
use std::io::{Read, Seek, SeekFrom};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

#[derive(Serialize, Debug, PartialEq)]
pub struct Alias {
    name: String,
    value: String,
}

#[derive(Serialize, Debug, PartialEq)]
pub struct Frequent {
    command: String,
    count: u32,
}

#[derive(Serialize)]
pub struct ShellCommands {
    shell: String,
    aliases: Vec<Alias>,
    frequent: Vec<Frequent>,
}

const HISTFILE_MARK: &str = "__NEODEX_HISTFILE=";
/// The end of the history file that's read: recent enough, and quick.
const HISTORY_TAIL: u64 = 2 * 1024 * 1024;
const FREQUENT_MAX: usize = 40;

/// Asks your login shell (so it loads your rc files, about a second).
pub fn read() -> ShellCommands {
    let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
    let out = ask_shell(&shell).unwrap_or_default();
    let mut aliases = Vec::new();
    let mut histfile = None;
    for line in out.lines() {
        if let Some(p) = line.strip_prefix(HISTFILE_MARK) {
            if !p.trim().is_empty() {
                histfile = Some(PathBuf::from(p.trim()));
            }
        } else if let Some(a) = parse_alias(line) {
            aliases.push(a);
        }
    }
    aliases.sort_by(|a, b| a.name.cmp(&b.name));
    aliases.dedup_by(|a, b| a.name == b.name);

    let home = std::env::var("HOME").map(PathBuf::from).unwrap_or_default();
    let candidates = histfile
        .into_iter()
        .chain([home.join(".zsh_history"), home.join(".bash_history")]);
    let frequent = candidates
        .filter_map(|p| tail(&p))
        .map(|bytes| top_commands(&history_lines(&bytes), FREQUENT_MAX))
        .find(|f| !f.is_empty())
        .unwrap_or_default();

    let name = shell.rsplit('/').next().unwrap_or("").to_string();
    ShellCommands { shell: name, aliases, frequent }
}

/// An interactive shell (so your rc files load) prints its aliases and HISTFILE, then exits.
/// Gives up after 5 s, e.g. if an rc file waits for input.
fn ask_shell(shell: &str) -> Option<String> {
    let mut child = Command::new(shell)
        .args(["-ic", &format!("alias; echo \"{HISTFILE_MARK}$HISTFILE\"")])
        .env("NEODEX_SHELL_INTEGRATION", "0")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut stdout = child.stdout.take()?;
    // Read as it comes: something the rc files started in the background can keep the pipe
    // open after the shell exits, so its end may never come.
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut buf = [0u8; 8192];
        while let Ok(n) = stdout.read(&mut buf) {
            if n == 0 || tx.send(buf[..n].to_vec()).is_err() {
                break;
            }
        }
    });
    let start = Instant::now();
    let deadline = start + Duration::from_secs(5);
    let mut out = Vec::new();
    loop {
        while let Ok(chunk) = rx.try_recv() {
            out.extend(chunk);
        }
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(25)),
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    }
    // The shell is done: take the rest, waiting briefly rather than for an end that may not come.
    let grace = Instant::now() + Duration::from_millis(300);
    while let Ok(chunk) = rx.recv_timeout(grace.saturating_duration_since(Instant::now())) {
        out.extend(chunk);
    }
    Some(String::from_utf8_lossy(&out).into_owned())
}

/// `name=value`, `name='value'` (zsh) or `alias name='value'` (bash).
fn parse_alias(line: &str) -> Option<Alias> {
    let line = line.strip_prefix("alias ").unwrap_or(line);
    let (name, value) = line.split_once('=')?;
    if name.is_empty() || name.chars().any(|c| c.is_whitespace() || c == '\'' || c == '"' || c == '$') {
        return None;
    }
    let value = match value.strip_prefix('\'').and_then(|v| v.strip_suffix('\'')) {
        Some(v) => v.replace("'\\''", "'"),
        None => value.to_string(),
    };
    Some(Alias { name: name.to_string(), value })
}

fn tail(path: &PathBuf) -> Option<Vec<u8>> {
    let mut f = std::fs::File::open(path).ok()?;
    let len = f.metadata().ok()?.len();
    f.seek(SeekFrom::Start(len.saturating_sub(HISTORY_TAIL))).ok()?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf).ok()?;
    Some(buf)
}

/// Commands from a zsh or bash history file, oldest first. zsh "metafies" some bytes
/// (0x83 then the byte xor 0x20); extended entries start `: <time>:<secs>;`. Multi-line
/// commands are left out.
fn history_lines(bytes: &[u8]) -> Vec<String> {
    let mut plain = Vec::with_capacity(bytes.len());
    let mut it = bytes.iter();
    while let Some(&b) = it.next() {
        if b == 0x83 {
            if let Some(&n) = it.next() {
                plain.push(n ^ 0x20);
            }
        } else {
            plain.push(b);
        }
    }
    let text = String::from_utf8_lossy(&plain);
    let mut out = Vec::new();
    let mut continued = false;
    for raw in text.lines() {
        let was_continued = continued;
        continued = raw.ends_with('\\');
        if was_continued || continued {
            continue;
        }
        let cmd = match raw.strip_prefix(": ") {
            Some(rest) if rest.split_once(';').is_some_and(|(t, _)| t.chars().all(|c| c.is_ascii_digit() || c == ':')) => {
                rest.split_once(';').map(|(_, c)| c).unwrap_or("")
            }
            _ => raw,
        };
        let cmd = cmd.trim();
        if !cmd.is_empty() && !cmd.starts_with('#') {
            out.push(cmd.to_string());
        }
    }
    out
}

/// The most used commands (2+ uses); ties go to the more recent one.
fn top_commands(lines: &[String], max: usize) -> Vec<Frequent> {
    let mut seen: HashMap<&str, (u32, usize)> = HashMap::new();
    for (i, l) in lines.iter().enumerate() {
        let e = seen.entry(l.as_str()).or_insert((0, i));
        e.0 += 1;
        e.1 = i;
    }
    let mut v: Vec<_> = seen.into_iter().filter(|(_, (n, _))| *n >= 2).collect();
    v.sort_by(|a, b| b.1 .0.cmp(&a.1 .0).then(b.1 .1.cmp(&a.1 .1)));
    v.into_iter()
        .take(max)
        .map(|(c, (n, _))| Frequent { command: c.to_string(), count: n })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_background_process_from_the_rc_files_doesnt_hang_reading_the_shell() {
        // A "shell" that leaves something running with its stdout.
        let script = std::env::temp_dir().join(format!("neodex-fake-shell-{}", std::process::id()));
        std::fs::write(&script, "#!/bin/sh\nsleep 20 &\necho ll=ls\n").unwrap();
        std::fs::set_permissions(&script, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
        let start = Instant::now();
        let out = ask_shell(script.to_str().unwrap());
        let _ = std::fs::remove_file(&script);
        assert!(start.elapsed() < Duration::from_secs(3), "took {:?}", start.elapsed());
        assert_eq!(out.as_deref().map(str::trim), Some("ll=ls"));
    }

    #[test]
    fn aliases_from_zsh_and_bash() {
        let a = |n: &str, v: &str| Some(Alias { name: n.into(), value: v.into() });
        assert_eq!(parse_alias("gst='git status'"), a("gst", "git status"));
        assert_eq!(parse_alias("g=git"), a("g", "git"));
        assert_eq!(parse_alias("alias ll='ls -l'"), a("ll", "ls -l"));
        assert_eq!(parse_alias("say='echo '\\''hi'\\'''"), a("say", "echo 'hi'"));
        assert_eq!(parse_alias("not an alias"), None);
        assert_eq!(parse_alias("[WARN] x=1"), None);
    }

    #[test]
    fn history_formats() {
        let raw = b": 1700000000:0;git status\n: 1700000001:0;ls\nls\necho one \\\ntwo\n: 1700000002:3;git status\n\xc3\x83";
        let lines = history_lines(raw);
        assert_eq!(lines[..4], ["git status", "ls", "ls", "git status"]);
        let top = top_commands(&lines, 10);
        assert_eq!(top, vec![
            Frequent { command: "git status".into(), count: 2 },
            Frequent { command: "ls".into(), count: 2 },
        ]);
    }

    #[test]
    fn zsh_metafied_bytes() {
        // "é" is c3 a9; zsh stores a9 as 0x83 0x89 (0x89 ^ 0x20 = 0xa9).
        let lines = history_lines(b"echo caf\xc3\x83\x89\n");
        assert_eq!(lines, ["echo café"]);
    }
}

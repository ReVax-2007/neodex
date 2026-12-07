//! What to do when macOS hands neoDEX a URL or a file: an `ssh://` link, a `.command`
//! script, or a folder (from Finder, the Dock icon, `open -a neoDEX`, or a browser).
//!
//! The command in `Run` is typed into a shell, so everything here is a shell-injection
//! boundary: URL parts are checked against strict character sets, and paths are quoted.

// Until lib.rs wires these up.

use std::path::{Path, PathBuf};

use serde::Serialize;

#[derive(Serialize, Debug, PartialEq, Eq, Clone)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum OpenRequest {
    /// Open a tab in this folder.
    Dir { path: PathBuf },
    /// Open a tab in `cwd` and run `command` there.
    Run { cwd: PathBuf, command: String },
}

/// Script extensions neoDEX runs when opened, like Terminal.app does with `.command`.
const SCRIPT_EXTENSIONS: [&str; 5] = ["command", "sh", "zsh", "bash", "tool"];

/// An `ssh://` or `file://` URL. Anything else, or anything that doesn't validate, is None.
pub fn from_url(url: &str, home: &Path) -> Option<OpenRequest> {
    if let Some(rest) = strip_scheme(url, "ssh") {
        return ssh(rest).map(|command| OpenRequest::Run {
            cwd: home.to_path_buf(),
            command,
        });
    }
    if let Some(rest) = strip_scheme(url, "file") {
        // file:///path or file://localhost/path; the path is percent-encoded.
        let path = rest.strip_prefix("localhost").unwrap_or(rest);
        if !path.starts_with('/') {
            return None;
        }
        return from_path(Path::new(&percent_decode(path)?));
    }
    None
}

fn strip_scheme<'a>(url: &'a str, scheme: &str) -> Option<&'a str> {
    let (s, rest) = url.split_once("://")?;
    s.eq_ignore_ascii_case(scheme).then_some(rest)
}

/// `[user@]host[:port][/anything]` → `ssh [-p port] [user@]host`.
fn ssh(rest: &str) -> Option<String> {
    // Whatever follows the authority (a path, query or fragment) has no meaning for ssh.
    let authority = rest.split(['/', '?', '#']).next()?;
    let (user, hostport) = match authority.rsplit_once('@') {
        Some((u, h)) => (Some(u), h),
        None => (None, authority),
    };
    if let Some(u) = user {
        if u.is_empty() || u.starts_with('-') || !u.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)) {
            return None;
        }
    }
    let (host, port) = split_host_port(hostport)?;
    let mut cmd = String::from("ssh ");
    if let Some(p) = port {
        cmd.push_str(&format!("-p {p} "));
    }
    if let Some(u) = user {
        cmd.push_str(u);
        cmd.push('@');
    }
    cmd.push_str(host);
    Some(cmd)
}

/// Host (a hostname or a bracketed IPv6 address) and an optional port, both validated.
fn split_host_port(s: &str) -> Option<(&str, Option<u16>)> {
    let (host, port) = if let Some(inner) = s.strip_prefix('[') {
        let end = inner.find(']')?;
        let addr = &inner[..end];
        if addr.is_empty() || !addr.chars().all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.') {
            return None;
        }
        let after = &inner[end + 1..];
        let port = match after {
            "" => None,
            p => Some(p.strip_prefix(':')?),
        };
        // ssh takes IPv6 addresses without brackets.
        (addr, port)
    } else {
        let (h, p) = match s.split_once(':') {
            Some((h, p)) => (h, Some(p)),
            None => (s, None),
        };
        if h.is_empty() || h.starts_with('-') || h.starts_with('.') || !h.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-') {
            return None;
        }
        (h, p)
    };
    let port = match port {
        None => None,
        Some(p) => {
            if p.is_empty() || p.len() > 5 || !p.chars().all(|c| c.is_ascii_digit()) {
                return None;
            }
            let n: u16 = p.parse().ok()?;
            if n == 0 {
                return None;
            }
            Some(n)
        }
    };
    Some((host, port))
}

fn percent_decode(s: &str) -> Option<String> {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = std::str::from_utf8(bytes.get(i + 1..i + 3)?).ok()?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// A folder opens a tab there; a script (or any executable file) runs in a tab in its folder.
pub fn from_path(path: &Path) -> Option<OpenRequest> {
    let meta = std::fs::metadata(path).ok()?;
    let abs = std::path::absolute(path).ok()?;
    if meta.is_dir() {
        return Some(OpenRequest::Dir { path: abs });
    }
    let is_script = abs
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| SCRIPT_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()));
    if !meta.is_file() || !(is_script || is_executable(&meta)) {
        return None;
    }
    Some(OpenRequest::Run {
        cwd: abs.parent().map(Path::to_path_buf).unwrap_or_else(|| PathBuf::from("/")),
        command: shell_quote(&abs.to_string_lossy()),
    })
}

#[cfg(unix)]
fn is_executable(meta: &std::fs::Metadata) -> bool {
    use std::os::unix::fs::PermissionsExt;
    meta.permissions().mode() & 0o111 != 0
}

#[cfg(not(unix))]
fn is_executable(_meta: &std::fs::Metadata) -> bool {
    false
}

/// POSIX single-quoting: safe for any string.
fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(cmd: &str) -> Option<OpenRequest> {
        Some(OpenRequest::Run { cwd: PathBuf::from("/Users/me"), command: cmd.into() })
    }
    fn url(u: &str) -> Option<OpenRequest> {
        from_url(u, Path::new("/Users/me"))
    }

    #[test]
    fn ssh_urls() {
        assert_eq!(url("ssh://example.com"), run("ssh example.com"));
        assert_eq!(url("ssh://me@example.com"), run("ssh me@example.com"));
        assert_eq!(url("SSH://me.x_y-z@host-1.local:2222/"), run("ssh -p 2222 me.x_y-z@host-1.local"));
        assert_eq!(url("ssh://[::1]:22"), run("ssh -p 22 ::1"));
        assert_eq!(url("ssh://[fe80::1]"), run("ssh fe80::1"));
        assert_eq!(url("ssh://host/some/path?x#y"), run("ssh host"));
    }

    #[test]
    fn ssh_urls_that_could_inject_are_refused() {
        for bad in [
            "ssh://host;rm -rf ~",
            "ssh://host$(id)",
            "ssh://host`id`",
            "ssh://-oProxyCommand=x",
            "ssh://-oProxyCommand=x@host",
            "ssh://a b",
            "ssh://user@host:99999",
            "ssh://user@host:0",
            "ssh://user@host:22x",
            "ssh://user@host:",
            "ssh://us%65r@host",
            "ssh://user@",
            "ssh://@host",
            "ssh://",
            "ssh://[::1;id]",
            "ssh://[::1]x",
            "ssh://host'",
            "ssh://host\"",
            "ssh://host\nid",
            "ssh://.hidden",
            "http://example.com",
            "ssh:host",
        ] {
            assert_eq!(url(bad), None, "{bad}");
        }
    }

    fn scratch(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("neodex-open-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn paths_folders_and_scripts() {
        let d = scratch("paths");
        let script = d.join("it's a script.command");
        std::fs::write(&script, "echo hi\n").unwrap();
        let text = d.join("notes.txt");
        std::fs::write(&text, "hi\n").unwrap();

        assert_eq!(from_path(&d), Some(OpenRequest::Dir { path: d.clone() }));
        let quoted = format!("'{}/it'\\''s a script.command'", d.display());
        assert_eq!(
            from_path(&script),
            Some(OpenRequest::Run { cwd: d.clone(), command: quoted.clone() })
        );
        assert_eq!(from_path(&text), None);
        assert_eq!(from_path(&d.join("missing.sh")), None);

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&text, std::fs::Permissions::from_mode(0o755)).unwrap();
            assert!(matches!(from_path(&text), Some(OpenRequest::Run { .. })));
        }

        // file:// URLs, percent-encoded.
        let encoded = format!("file://{}/it's%20a%20script.command", d.display());
        assert_eq!(url(&encoded), Some(OpenRequest::Run { cwd: d.clone(), command: quoted }));
        assert_eq!(url(&format!("file://localhost{}", d.display())), Some(OpenRequest::Dir { path: d.clone() }));
        assert_eq!(url("file://otherhost/etc"), None);
        assert_eq!(url("file:///nope%zz"), None);
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn serializes_with_a_kind_tag() {
        let r = OpenRequest::Run { cwd: PathBuf::from("/a"), command: "ls".into() };
        assert_eq!(serde_json::to_string(&r).unwrap(), r#"{"kind":"run","cwd":"/a","command":"ls"}"#);
        let r = OpenRequest::Dir { path: PathBuf::from("/a") };
        assert_eq!(serde_json::to_string(&r).unwrap(), r#"{"kind":"dir","path":"/a"}"#);
    }
}

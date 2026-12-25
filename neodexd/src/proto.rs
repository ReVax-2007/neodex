//! How clients talk to `neodexd` over its Unix socket.
//!
//! Every connection starts with one JSON line, a [`Hello`]. A control connection then sends
//! [`Request`] lines and gets one [`Reply`] line each. An attach connection switches to
//! binary frames: `[kind: u8][len: u32 big-endian][data]`.

use std::io::{self, Read, Write};

use serde::{Deserialize, Serialize};

use crate::layout::Workspace;

#[derive(Serialize, Deserialize, Debug, PartialEq)]
#[serde(tag = "hello", rename_all = "snake_case")]
pub enum Hello {
    Control,
    /// Show a pane: its output so far, then live; input and size changes go to it.
    Attach { pane: u32, cols: u16, rows: u16 },
}

#[derive(Serialize, Deserialize, Debug, PartialEq)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Request {
    /// Live and saved workspaces.
    List,
    /// A new workspace from a layout (or one shell in `cwd`).
    Create { name: String, layout: Option<Workspace>, cwd: Option<String> },
    /// A live workspace, with pane ids.
    Get { name: String },
    /// The app changed tabs, splits or floating panes. Every pane in it must be live and
    /// belong to this workspace.
    SetLayout { name: String, workspace: Workspace },
    /// A new pane for the workspace (the app then puts it in the layout).
    Spawn { name: String, cwd: Option<String>, run: Option<String> },
    /// End a pane's shell and take it out of its workspace.
    KillPane { pane: u32 },
    /// End a workspace's shells. Its saved copy stays, for `resurrect`.
    Kill { name: String },
    /// Bring back a saved workspace: same tabs, each pane in its last folder.
    Resurrect { name: String },
    /// Delete a saved workspace.
    Forget { name: String },
    Rename { name: String, to: String },
    /// A pane's folder and foreground program.
    PaneInfo { pane: u32 },
    /// Type text into a pane, as if from the keyboard (`\r` runs a command line).
    Input { pane: u32, text: String },
    /// Save everything and exit (shells end).
    Stop,
}

#[derive(Serialize, Deserialize, Debug)]
pub struct Reply {
    pub ok: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub data: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct Summary {
    pub name: String,
    /// Shells running (false: saved only, can be resurrected).
    pub live: bool,
    pub tabs: usize,
    pub panes: usize,
    /// Terminals showing one of its panes now.
    pub attached: usize,
}

#[derive(Serialize, Deserialize, Debug, PartialEq)]
pub struct PaneInfo {
    pub cwd: Option<String>,
    pub program: Option<String>,
}

// ── Attach frames ───────────────────────────────────────────────────────────────────

/// Client → daemon: typed bytes.
pub const INPUT: u8 = 0;
/// Client → daemon: new size, `cols: u16, rows: u16` big-endian.
pub const RESIZE: u8 = 1;
/// Daemon → client: the pane's output.
pub const OUTPUT: u8 = 2;
/// Daemon → client: the shell ended, `code: i32` big-endian. Last frame.
pub const EXIT: u8 = 3;
/// Daemon → client: the program whose output follows (its name; empty at the shell's
/// prompt). Clients skip kinds they don't know, so older ones aren't bothered.
pub const PROGRAM: u8 = 4;

/// The largest frame accepted (a sanity limit on what a peer can make us allocate).
pub const MAX_FRAME: usize = 4 << 20;

pub fn write_frame(w: &mut impl Write, kind: u8, data: &[u8]) -> io::Result<()> {
    let mut head = [0u8; 5];
    head[0] = kind;
    head[1..].copy_from_slice(&(data.len() as u32).to_be_bytes());
    w.write_all(&head)?;
    w.write_all(data)?;
    w.flush()
}

pub fn read_frame(r: &mut impl Read) -> io::Result<(u8, Vec<u8>)> {
    let mut head = [0u8; 5];
    r.read_exact(&mut head)?;
    let len = u32::from_be_bytes(head[1..].try_into().unwrap()) as usize;
    if len > MAX_FRAME {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "frame too large"));
    }
    let mut data = vec![0; len];
    r.read_exact(&mut data)?;
    Ok((head[0], data))
}

pub fn resize_data(cols: u16, rows: u16) -> [u8; 4] {
    let mut d = [0u8; 4];
    d[..2].copy_from_slice(&cols.to_be_bytes());
    d[2..].copy_from_slice(&rows.to_be_bytes());
    d
}

pub fn parse_resize(d: &[u8]) -> Option<(u16, u16)> {
    (d.len() == 4).then(|| (u16::from_be_bytes([d[0], d[1]]), u16::from_be_bytes([d[2], d[3]])))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn frames_round_trip() {
        let mut buf = Vec::new();
        write_frame(&mut buf, OUTPUT, b"hello").unwrap();
        write_frame(&mut buf, RESIZE, &resize_data(120, 40)).unwrap();
        let mut r = &buf[..];
        assert_eq!(read_frame(&mut r).unwrap(), (OUTPUT, b"hello".to_vec()));
        let (k, d) = read_frame(&mut r).unwrap();
        assert_eq!((k, parse_resize(&d)), (RESIZE, Some((120, 40))));
        assert!(read_frame(&mut r).is_err(), "end of stream");
    }

    #[test]
    fn refuses_huge_frames() {
        let mut buf = vec![INPUT];
        buf.extend_from_slice(&u32::MAX.to_be_bytes());
        assert!(read_frame(&mut &buf[..]).is_err());
    }

    #[test]
    fn messages_are_tagged_json() {
        let r: Request = serde_json::from_str(r#"{"op":"kill_pane","pane":3}"#).unwrap();
        assert_eq!(r, Request::KillPane { pane: 3 });
        let h: Hello = serde_json::from_str(r#"{"hello":"attach","pane":1,"cols":80,"rows":24}"#).unwrap();
        assert_eq!(h, Hello::Attach { pane: 1, cols: 80, rows: 24 });
    }
}

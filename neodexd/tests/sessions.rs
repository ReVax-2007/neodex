//! The daemon end to end: a workspace from a layout, detaching and reattaching with replay,
//! a shell that outlives its terminal, killing and resurrecting a workspace.

use std::io::BufReader;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, Instant};

use neodexd::client::{self, Control};
use neodexd::layout::{self, Workspace};
use neodexd::proto::{self, Request, Summary};

fn wait_for_socket(dir: &Path) -> UnixStream {
    let start = Instant::now();
    loop {
        if let Ok(s) = client::connect(dir) {
            return s;
        }
        assert!(start.elapsed() < Duration::from_secs(5), "daemon didn't start");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn ask(c: &mut Control, req: Request) -> serde_json::Value {
    c.request(&req).unwrap().unwrap_or_else(|e| panic!("{e}"))
}

/// Read a pane's output until `needle` appears (or fail after a few seconds).
fn read_until(r: &mut BufReader<UnixStream>, needle: &str) -> String {
    r.get_ref().set_read_timeout(Some(Duration::from_millis(200))).unwrap();
    let start = Instant::now();
    let mut seen = Vec::new();
    while start.elapsed() < Duration::from_secs(8) {
        if let Ok((kind, data)) = proto::read_frame(r) {
            if kind == proto::OUTPUT {
                seen.extend_from_slice(&data);
                if String::from_utf8_lossy(&seen).contains(needle) {
                    return String::from_utf8_lossy(&seen).into_owned();
                }
            }
        }
    }
    panic!("never saw {needle:?}; got {:?}", String::from_utf8_lossy(&seen));
}

fn attach(dir: &Path, pane: u32) -> (BufReader<UnixStream>, UnixStream) {
    client::attach(client::connect(dir).unwrap(), pane, 100, 30).unwrap()
}

#[test]
fn sessions_outlive_terminals_and_workspaces_come_back() {
    // A plain shell, so the test doesn't depend on (or run) your shell config.
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    let work = tmp.path().join("project");
    std::fs::create_dir(&work).unwrap();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let mut c = Control::new(wait_for_socket(&dir)).unwrap();

    // A workspace from a layout: two tabs, a split and a floating pane.
    let text = format!(
        "cwd = \"{}\"\n[[tabs]]\nname = \"dev\"\ndirection = \"right\"\n[[tabs.panes]]\nrun = \"echo first-pane\"\n[[tabs.panes]]\n[[tabs.floating]]\n[[tabs]]\nname = \"two\"\n",
        work.display()
    );
    let ws = layout::parse_layout(&text, Path::new("/nonexistent-home"), Path::new("/")).unwrap();
    let live: Workspace = serde_json::from_value(ask(&mut c, Request::Create { name: "proj".into(), layout: Some(ws), cwd: None })).unwrap();
    let ids = layout::pane_ids(&live);
    assert_eq!(ids.len(), 4, "two tiled, one floating, one in tab two");
    let first = ids[0];

    // Attach: the layout's command ran; typed input reaches the shell.
    let (mut r, mut w) = attach(&dir, first);
    read_until(&mut r, "first-pane");
    proto::write_frame(&mut w, proto::INPUT, b"cd sub 2>/dev/null || mkdir sub && cd sub; echo marker-$((40+2))\r").unwrap();
    read_until(&mut r, "marker-42");
    // Detach (the terminal closes). The shell keeps running.
    drop((r, w));

    let list: Vec<Summary> = serde_json::from_value(ask(&mut c, Request::List)).unwrap();
    assert_eq!(list.len(), 1);
    assert!(list[0].live && list[0].panes == 4);

    // Reattach: everything printed so far comes back first, then it's live again.
    let (mut r, mut w) = attach(&dir, first);
    let replay = read_until(&mut r, "marker-42");
    assert!(replay.contains("first-pane"), "replay has the whole session");
    proto::write_frame(&mut w, proto::INPUT, b"echo still-$((1+1))\r").unwrap();
    read_until(&mut r, "still-2");

    // Another client can type into the pane (the Commands panel does).
    ask(&mut c, Request::Input { pane: first, text: "echo typed-$((2+3))\r".into() });
    read_until(&mut r, "typed-5");

    // The daemon knows the pane's folder (from the kernel, no shell hooks needed).
    let info = ask(&mut c, Request::PaneInfo { pane: first });
    let cwd = info["cwd"].as_str().unwrap().to_string();
    assert!(cwd.ends_with("/project/sub"), "{cwd}");

    // Closing a pane closes up its split.
    ask(&mut c, Request::KillPane { pane: ids[1] });
    let now: Workspace = serde_json::from_value(ask(&mut c, Request::Get { name: "proj".into() })).unwrap();
    assert_eq!(layout::pane_ids(&now).len(), 3);

    // Kill: the shells end (attached terminals are told), the workspace stays saved.
    r.get_ref().set_read_timeout(Some(Duration::from_millis(200))).unwrap();
    ask(&mut c, Request::Kill { name: "proj".into() });
    let start = Instant::now();
    loop {
        match proto::read_frame(&mut r) {
            Ok((proto::EXIT, _)) => break,
            Err(e) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            _ => assert!(start.elapsed() < Duration::from_secs(5), "no exit after kill"),
        }
    }
    let list: Vec<Summary> = serde_json::from_value(ask(&mut c, Request::List)).unwrap();
    assert_eq!(list.len(), 1);
    assert!(!list[0].live, "saved, not running");
    assert_eq!(list[0].panes, 3);

    // Resurrect: same tabs, and the pane starts in the folder it had moved to.
    let back: Workspace = serde_json::from_value(ask(&mut c, Request::Resurrect { name: "proj".into() })).unwrap();
    assert_eq!(back.tabs.len(), 2);
    assert_eq!(back.tabs[0].floating.len(), 1);
    let pane = layout::pane_ids(&back)[0];
    let (mut r, mut w) = attach(&dir, pane);
    read_until(&mut r, "first-pane"); // its command runs again
    proto::write_frame(&mut w, proto::INPUT, b"pwd\r").unwrap();
    read_until(&mut r, "/project/sub");

    // A shell that exits on its own leaves the workspace; the last one ends it for good.
    for id in layout::pane_ids(&back) {
        let (_r, mut w) = attach(&dir, id);
        proto::write_frame(&mut w, proto::INPUT, b"exit\r").unwrap();
    }
    let start = Instant::now();
    loop {
        let list: Vec<Summary> = serde_json::from_value(ask(&mut c, Request::List)).unwrap();
        if list.is_empty() {
            break;
        }
        assert!(start.elapsed() < Duration::from_secs(5), "workspace didn't end: {list:?}");
        std::thread::sleep(Duration::from_millis(50));
    }

    // Names are checked before they become file names.
    let err = c.request(&Request::Create { name: "../x".into(), layout: None, cwd: None }).unwrap().unwrap_err();
    assert!(err.contains("can't be a workspace name"), "{err}");

    ask(&mut c, Request::Stop);
}

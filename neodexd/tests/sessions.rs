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

#[test]
fn a_pane_that_stops_reading_input_doesnt_stall_the_daemon() {
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let mut c = Control::new(wait_for_socket(&dir)).unwrap();
    let live: Workspace = serde_json::from_value(ask(&mut c, Request::Create { name: "w".into(), layout: None, cwd: None })).unwrap();
    let stuck = layout::pane_ids(&live)[0];
    // A raw-mode program that sleeps instead of reading: a big paste fills the pty and blocks.
    let (mut r, mut w) = attach(&dir, stuck);
    proto::write_frame(&mut w, proto::INPUT, b"stty raw -echo; echo stuck-$((1+1)); sleep 30\r").unwrap();
    read_until(&mut r, "stuck-2");
    {
        let dir = dir.clone();
        std::thread::spawn(move || {
            let mut c = Control::new(client::connect(&dir).unwrap()).unwrap();
            let _ = c.request(&Request::Input { pane: stuck, text: "x".repeat(256 * 1024) });
        });
    }
    std::thread::sleep(Duration::from_millis(300));
    // Everything else still answers.
    let start = Instant::now();
    let other: u64 = ask(&mut c, Request::Spawn { name: "w".into(), cwd: None, run: Some("echo other-$((3*3))".into()) }).as_u64().unwrap();
    let (mut r2, _w2) = attach(&dir, other as u32);
    read_until(&mut r2, "other-9");
    assert!(start.elapsed() < Duration::from_secs(5));
    let _ = ask(&mut c, Request::Kill { name: "w".into() });
    let _ = c.request(&Request::Stop);
}

#[test]
fn a_layout_cant_drop_a_running_pane() {
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let mut c = Control::new(wait_for_socket(&dir)).unwrap();
    let ws = layout::parse_layout("[[tabs]]\n[[tabs]]\n", Path::new("/nonexistent-home"), Path::new("/")).unwrap();
    let mut live: Workspace = serde_json::from_value(ask(&mut c, Request::Create { name: "w".into(), layout: Some(ws), cwd: None })).unwrap();
    assert_eq!(layout::pane_ids(&live).len(), 2);
    live.tabs.pop();
    live.active = 0;
    let err = c.request(&Request::SetLayout { name: "w".into(), workspace: live }).unwrap().unwrap_err();
    assert!(err.contains("missing from the layout"), "{err}");
    let now: Workspace = serde_json::from_value(ask(&mut c, Request::Get { name: "w".into() })).unwrap();
    assert_eq!(layout::pane_ids(&now).len(), 2, "unchanged");
    let _ = ask(&mut c, Request::Kill { name: "w".into() });
    let _ = c.request(&Request::Stop);
}

#[test]
fn long_start_commands_dont_stall_the_daemon_and_closed_shells_end() {
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let mut c = Control::new(wait_for_socket(&dir)).unwrap();
    // 10 KB: more than a pty holds before the shell reads it. Refused in a new pane or a layout
    // file (macOS would drop some of it), but an old saved workspace can hold one.
    let run = (0..200).map(|i| format!("echo line-{i}-{}", "x".repeat(40))).collect::<Vec<_>>().join("\n");
    let long: Workspace = serde_json::from_value(serde_json::json!({ "tabs": [{ "name": "t", "root": { "run": run } }] })).unwrap();
    let start = Instant::now();
    ask(&mut c, Request::Create { name: "main".into(), layout: Some(long), cwd: None });
    ask(&mut c, Request::List);
    assert!(start.elapsed() < Duration::from_secs(2), "the daemon answers at once");
    assert!(c.request(&Request::Spawn { name: "main".into(), cwd: None, run: Some(run) }).unwrap().unwrap_err().contains("script"));

    // Output comes with the name of the program that made it.
    let id: u32 = serde_json::from_value(ask(&mut c, Request::Spawn { name: "main".into(), cwd: None, run: None })).unwrap();
    let (mut r, mut w) = attach(&dir, id);
    r.get_ref().set_read_timeout(Some(Duration::from_secs(8))).unwrap();
    proto::write_frame(&mut w, proto::INPUT, b"sleep 0.2; perl -e '$| = 1; print 6*7, qq(-answer); sleep 1'\r").unwrap();
    let mut program = String::new();
    loop {
        let (kind, data) = proto::read_frame(&mut r).unwrap();
        if kind == proto::PROGRAM {
            program = String::from_utf8(data).unwrap();
        } else if String::from_utf8_lossy(&data).contains("42-answer") {
            break;
        }
    }
    assert!(program.starts_with("perl"), "{program}");

    // A shell that ignores the hangup is ended anyway.
    let id: u32 = serde_json::from_value(ask(&mut c, Request::Spawn { name: "main".into(), cwd: None, run: Some("trap '' HUP; echo pid=$$=".into()) })).unwrap();
    let (mut r, _w) = attach(&dir, id);
    let pid: i32 = loop {
        let seen = read_until(&mut r, "=");
        if let Some(p) = seen.split("pid=").filter_map(|s| s.split('=').next()?.parse().ok()).next() {
            break p;
        }
    };
    ask(&mut c, Request::KillPane { pane: id });
    std::thread::sleep(Duration::from_millis(4000));
    assert_ne!(unsafe { libc::kill(pid, 0) }, 0, "still running");
    ask(&mut c, Request::Stop);
}

#[test]
fn a_terminal_that_stops_reading_only_holds_up_its_own_pane() {
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let mut c = Control::new(wait_for_socket(&dir)).unwrap();
    let live: Workspace = serde_json::from_value(ask(&mut c, Request::Create { name: "w".into(), layout: None, cwd: None })).unwrap();
    let noisy = layout::pane_ids(&live)[0];
    // Attached, never read: its socket fills and writes to it block.
    let (_unread, mut w) = attach(&dir, noisy);
    proto::write_frame(&mut w, proto::INPUT, b"i=0; while [ $i -lt 20000 ]; do echo line-$i-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; i=$((i+1)); done; echo all-$((40+2))\r").unwrap();
    let start = Instant::now();
    let mut slowest = Duration::ZERO;
    while start.elapsed() < Duration::from_millis(2500) {
        let t = Instant::now();
        ask(&mut c, Request::List);
        slowest = slowest.max(t.elapsed());
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(slowest < Duration::from_millis(500), "the daemon stalled for {slowest:?}");
    // It's cut off, and the pane carries on: another terminal gets all of the end, in order.
    let (mut r, _w) = attach(&dir, noisy);
    let seen = read_until(&mut r, "all-42");
    let numbers: Vec<u32> = seen.split("line-").skip(2).filter_map(|s| s.split('-').next()?.parse().ok()).collect();
    assert!(numbers.windows(2).all(|p| p[1] == p[0] + 1), "output lost or out of order");
    // Killing a pane whose terminal is stuck doesn't wait for it either.
    let t = Instant::now();
    ask(&mut c, Request::Kill { name: "w".into() });
    assert!(t.elapsed() < Duration::from_millis(500));
    ask(&mut c, Request::Stop);
}

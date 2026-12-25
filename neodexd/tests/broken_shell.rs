//! In its own file, so in its own process: $NEODEXD_SHELL is for the whole process.

use std::time::{Duration, Instant};

use neodexd::client::{self, Control};
use neodexd::layout::{self, Workspace};
use neodexd::proto::Request;

#[test]
fn a_saved_workspace_survives_a_shell_that_wont_start() {
    std::env::set_var("NEODEXD_SHELL", "/usr/bin/false");
    let tmp = tempfile::Builder::new().prefix("nd").tempdir_in("/tmp").unwrap();
    let dir = tmp.path().to_path_buf();
    let saved = dir.join("workspaces/proj.json");
    std::fs::create_dir_all(saved.parent().unwrap()).unwrap();
    std::fs::write(&saved, r#"{"tabs":[{"name":"a","root":{"cwd":"/tmp"}},{"name":"b","root":{"cwd":"/usr"}}]}"#).unwrap();
    {
        let dir = dir.clone();
        std::thread::spawn(move || neodexd::server::serve(&dir).unwrap());
    }
    let start = Instant::now();
    let conn = loop {
        match client::connect(&dir) {
            Ok(s) => break s,
            Err(e) => assert!(start.elapsed() < Duration::from_secs(5), "{e}"),
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    let mut c = Control::new(conn).unwrap();
    c.request(&Request::Resurrect { name: "proj".into() }).unwrap().unwrap();
    std::thread::sleep(Duration::from_millis(700));
    assert!(c.request(&Request::Get { name: "proj".into() }).unwrap().is_err(), "its shells ended");
    let mut ws: Workspace = serde_json::from_str(&std::fs::read_to_string(&saved).unwrap()).unwrap();
    assert_eq!(ws.tabs.len(), 2);
    assert_eq!(layout::slots_mut(&mut ws.tabs[1])[0].1.as_deref(), Some("/usr"));

    // Names that differ only in case are one file.
    std::env::set_var("NEODEXD_SHELL", "/bin/sh");
    c.request(&Request::Resurrect { name: "proj".into() }).unwrap().unwrap();
    assert!(c.request(&Request::Resurrect { name: "PROJ".into() }).unwrap().unwrap_err().contains("already running"));
    assert!(c.request(&Request::Forget { name: "Proj".into() }).unwrap().is_err());
    assert!(saved.exists());
    c.request(&Request::Stop).unwrap().unwrap();
}

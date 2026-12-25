//! `neodexd`: neoDEX's session daemon and its command line.

use std::path::PathBuf;
use std::process::ExitCode;

use neodexd::client::{self, Control};
use neodexd::layout::{self, Workspace};
use neodexd::paths;
use neodexd::proto::{Request, Summary};

const HELP: &str = "neodexd: shells that outlive neoDEX, in workspaces you can bring back

  neodexd ls                          workspaces, running and saved
  neodexd new NAME [--layout FILE] [--cwd DIR]
                                      start a workspace (from a layout file)
  neodexd attach NAME                 this terminal shows the workspace's first pane
  neodexd attach-pane ID              this terminal shows pane ID (the app uses this)
  neodexd kill NAME                   end its shells; it stays saved
  neodexd resurrect NAME              bring a saved workspace back
  neodexd forget NAME                 delete a saved workspace
  neodexd rename NAME NEW
  neodexd layout-check FILE           check a layout file
  neodexd highlight [on|off]          colour IPs, URLs, errors… in pane output
                                      (rules: ~/.config/neodex/highlight.toml)
  neodexd serve                       run the daemon (started for you when needed)
  neodexd stop                        save everything, end every shell, stop the daemon

Files: $NEODEXD_DIR, or ~/Library/Application Support/neoDEX";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(code) => ExitCode::from(code),
        Err(e) => {
            eprintln!("neodexd: {e}");
            ExitCode::FAILURE
        }
    }
}

fn flag(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

fn control() -> Result<Control, String> {
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let s = client::connect_or_start(&paths::default_dir(), &exe).map_err(|e| format!("can't reach the daemon: {e}"))?;
    Control::new(s).map_err(|e| e.to_string())
}

fn ask(req: Request) -> Result<serde_json::Value, String> {
    control()?.request(&req).map_err(|e| e.to_string())?
}

fn read_layout(file: &str) -> Result<Workspace, String> {
    let text = std::fs::read_to_string(file).map_err(|e| format!("{file}: {e}"))?;
    let base = std::env::current_dir().map_err(|e| e.to_string())?;
    layout::parse_layout(&text, &paths::home(), &base).map_err(|e| format!("{file}: {e}"))
}

fn run(args: &[String]) -> Result<u8, String> {
    let name = || args.get(1).cloned().ok_or("which workspace?".to_string());
    match args.first().map(String::as_str) {
        None | Some("help" | "-h" | "--help") => println!("{HELP}"),
        Some("serve") => neodexd::server::serve(&paths::default_dir()).map_err(|e| e.to_string())?,
        Some("ls") => {
            let list: Vec<Summary> = serde_json::from_value(ask(Request::List)?).map_err(|e| e.to_string())?;
            if args.iter().any(|a| a == "--json") {
                println!("{}", serde_json::to_string_pretty(&list).unwrap());
                return Ok(0);
            } else if list.is_empty() {
                println!("No workspaces. Start one with: neodexd new NAME");
            }
            for s in list {
                let state = if s.live {
                    format!("running, {} attached", s.attached)
                } else {
                    "saved (neodexd resurrect)".into()
                };
                println!("{:<20} {} tab{}, {} pane{}  {state}", s.name, s.tabs, plural(s.tabs), s.panes, plural(s.panes));
            }
        }
        Some("new") => {
            let layout = flag(args, "--layout").map(|f| read_layout(&f)).transpose()?;
            let cwd = flag(args, "--cwd")
                .or_else(|| std::env::current_dir().ok().map(|d| d.to_string_lossy().into_owned()));
            ask(Request::Create { name: name()?, layout, cwd })?;
            println!("Started {}. Attach with: neodexd attach {}", name()?, name()?);
        }
        Some("attach") => {
            let ws: Workspace = serde_json::from_value(ask(Request::Get { name: name()? })?).map_err(|e| e.to_string())?;
            let pane = *layout::pane_ids(&ws).first().ok_or("the workspace has no panes")?;
            return attach(pane);
        }
        Some("attach-pane") => {
            let pane = name()?.parse().map_err(|_| "pane ids are numbers".to_string())?;
            return attach(pane);
        }
        Some("kill") => {
            ask(Request::Kill { name: name()? })?;
        }
        Some("resurrect") => {
            ask(Request::Resurrect { name: name()? })?;
            println!("Brought back {}. Attach with: neodexd attach {}", name()?, name()?);
        }
        Some("forget") => {
            ask(Request::Forget { name: name()? })?;
        }
        Some("rename") => {
            let to = args.get(2).cloned().ok_or("rename to what?")?;
            ask(Request::Rename { name: name()?, to })?;
        }
        Some("layout-check") => {
            let ws = read_layout(&name()?)?;
            let panes: usize = ws.tabs.clone().iter_mut().map(|t| layout::slots_mut(t).len()).sum();
            println!("OK: {} tab{}, {} pane{}", ws.tabs.len(), plural(ws.tabs.len()), panes, plural(panes));
        }
        Some("highlight") => {
            let dir = paths::default_dir();
            let flag = paths::highlight_flag(&dir);
            match args.get(1).map(String::as_str) {
                Some("on") => {
                    paths::prepare(&dir).map_err(|e| e.to_string())?;
                    std::fs::write(&flag, "").map_err(|e| e.to_string())?;
                }
                Some("off") => match std::fs::remove_file(&flag) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.to_string()),
                    _ => {}
                },
                None => {}
                Some(_) => return Err("highlight on, off, or nothing to see which".into()),
            }
            println!("Output highlighting is {}", if flag.exists() { "on" } else { "off" });
            let (_, problems) = neodexd::highlight::RuleBook::load(&paths::home().join(".config/neodex/highlight.toml"));
            for p in problems {
                eprintln!("highlight.toml: {p}");
            }
        }
        Some("stop") => match client::connect(&paths::default_dir()) {
            Ok(s) => {
                Control::new(s).map_err(|e| e.to_string())?.request(&Request::Stop).map_err(|e| e.to_string())??;
            }
            Err(_) => println!("neodexd isn't running"),
        },
        Some(other) => return Err(format!("unknown command \"{other}\" (neodexd help)")),
    }
    Ok(0)
}

fn attach(pane: u32) -> Result<u8, String> {
    let exe: PathBuf = std::env::current_exe().map_err(|e| e.to_string())?;
    let code = client::attach_pane(&paths::default_dir(), &exe, pane).map_err(|e| e.to_string())?;
    Ok(code.clamp(0, 255) as u8)
}

fn plural(n: usize) -> &'static str {
    if n == 1 { "" } else { "s" }
}

//! Workspaces: named sets of tabs, each a tree of tiled panes plus floating panes.
//!
//! One model serves three uses: a layout file (no pane ids yet), a live workspace in the
//! daemon (every pane has an id), and a saved workspace for resurrection (no ids; each pane's
//! last folder and its command).

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Direction {
    /// Children side by side.
    Right,
    /// Children stacked.
    Down,
}

/// A pane (no `panes`) or a split of its `panes` in `direction`.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(deny_unknown_fields)]
pub struct Node {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub direction: Option<Direction>,
    /// Percent of the parent split; panes without one share what's left.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<f64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub panes: Vec<Node>,
    /// The live pane's id (absent in layout files and saved workspaces).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pane: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    /// A command typed into the pane's shell once it starts.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run: Option<String>,
}

/// A pane over the tiled ones; position and size in percent of the tab.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(deny_unknown_fields)]
pub struct Floating {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pane: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cwd: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run: Option<String>,
    #[serde(default = "default_x")]
    pub x: f64,
    #[serde(default = "default_x")]
    pub y: f64,
    #[serde(default = "default_w")]
    pub width: f64,
    #[serde(default = "default_w")]
    pub height: f64,
}
fn default_x() -> f64 {
    20.0
}
fn default_w() -> f64 {
    60.0
}

pub const TAB_COLORS: [&str; 7] = ["red", "orange", "yellow", "green", "blue", "purple", "gray"];

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(deny_unknown_fields)]
pub struct Tab {
    #[serde(default)]
    pub name: String,
    /// One of [`TAB_COLORS`]. Left out when unset: daemons before 0.3 refuse keys they
    /// don't know.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    pub root: Node,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub floating: Vec<Floating>,
}

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq, Default)]
#[serde(deny_unknown_fields)]
pub struct Workspace {
    pub tabs: Vec<Tab>,
    #[serde(default)]
    pub active: usize,
}

// ── Layout files ────────────────────────────────────────────────────────────────────

/// A tab as written in a layout file: its root pane's fields inline (see README.md).
#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
struct FileTab {
    #[serde(default)]
    name: String,
    color: Option<String>,
    direction: Option<Direction>,
    #[serde(default)]
    panes: Vec<Node>,
    cwd: Option<String>,
    run: Option<String>,
    #[serde(default)]
    floating: Vec<Floating>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LayoutFile {
    cwd: Option<String>,
    tabs: Vec<FileTab>,
}

/// macOS keeps 1024 bytes typed before a shell is ready and drops the rest.
pub fn check_run(run: &str) -> Result<(), String> {
    if run.len() > 1000 {
        return Err("a run command is over 1000 characters; put it in a script and run that".into());
    }
    Ok(())
}

/// Read a layout file's text. Folders become absolute: `~` is `home`, relative ones are
/// under the file's `cwd` (or `base`).
pub fn parse_layout(text: &str, home: &Path, base: &Path) -> Result<Workspace, String> {
    let file: LayoutFile = toml::from_str(text).map_err(|e| e.to_string())?;
    let root_cwd = match &file.cwd {
        Some(c) => resolve(c, home, base),
        None => base.to_path_buf(),
    };
    let tabs = file
        .tabs
        .into_iter()
        .enumerate()
        .map(|(i, t)| Tab {
            name: if t.name.is_empty() { format!("tab {}", i + 1) } else { t.name },
            color: t.color,
            root: Node { direction: t.direction, size: None, panes: t.panes, pane: None, cwd: t.cwd, run: t.run },
            floating: t.floating,
        })
        .collect();
    let mut ws = Workspace { tabs, active: 0 };
    validate(&ws)?;
    for tab in &mut ws.tabs {
        let name = tab.name.clone();
        for (_, _, run) in slots_mut(tab) {
            if let Some(run) = run {
                check_run(run).map_err(|e| format!("{name}: {e}"))?;
            }
        }
        let tab_cwd = tab.root.cwd.as_deref().map(|c| resolve(c, home, &root_cwd)).unwrap_or_else(|| root_cwd.clone());
        resolve_tree(&mut tab.root, home, &root_cwd);
        for f in &mut tab.floating {
            let c = f.cwd.as_deref().map(|c| resolve(c, home, &tab_cwd)).unwrap_or_else(|| tab_cwd.clone());
            f.cwd = Some(c.to_string_lossy().into_owned());
        }
    }
    Ok(ws)
}

fn resolve(p: &str, home: &Path, base: &Path) -> PathBuf {
    if p == "~" {
        home.to_path_buf()
    } else if let Some(rest) = p.strip_prefix("~/") {
        home.join(rest)
    } else {
        base.join(p) // an absolute `p` replaces `base`
    }
}

fn resolve_tree(n: &mut Node, home: &Path, inherited: &Path) {
    let here = n.cwd.as_deref().map(|c| resolve(c, home, inherited)).unwrap_or_else(|| inherited.to_path_buf());
    if n.panes.is_empty() {
        n.cwd = Some(here.to_string_lossy().into_owned());
    } else {
        n.cwd = None;
        for c in &mut n.panes {
            resolve_tree(c, home, &here);
        }
    }
}

/// Check a workspace's shape: at least one tab, sizes and positions in range.
pub fn validate(ws: &Workspace) -> Result<(), String> {
    if ws.tabs.is_empty() {
        return Err("a workspace needs at least one tab".into());
    }
    for (i, t) in ws.tabs.iter().enumerate() {
        let name = if t.name.is_empty() { format!("tab {}", i + 1) } else { t.name.clone() };
        if let Some(c) = &t.color {
            if !TAB_COLORS.contains(&c.as_str()) {
                return Err(format!("{name}: color \"{c}\" isn't one of {}", TAB_COLORS.join(", ")));
            }
        }
        check_node(&t.root, &name)?;
        for f in &t.floating {
            let ok = |v: f64| (0.0..=100.0).contains(&v);
            if !(ok(f.x) && ok(f.y) && f.width >= 5.0 && f.height >= 5.0 && f.x + f.width <= 100.0 && f.y + f.height <= 100.0) {
                return Err(format!("{name}: a floating pane must fit in the tab (x + width and y + height at most 100, sizes at least 5)"));
            }
        }
    }
    Ok(())
}

fn check_node(n: &Node, tab: &str) -> Result<(), String> {
    if let Some(s) = n.size {
        if !(1.0..=99.0).contains(&s) {
            return Err(format!("{tab}: size must be between 1 and 99 (percent), not {s}"));
        }
    }
    if n.panes.is_empty() {
        if n.direction.is_some() {
            return Err(format!("{tab}: direction is set but there are no panes to split"));
        }
        return Ok(());
    }
    if n.pane.is_some() || n.run.is_some() {
        return Err(format!("{tab}: a split can't have a command or pane of its own; put it in one of its panes"));
    }
    let given: f64 = n.panes.iter().filter_map(|c| c.size).sum();
    if given > 100.0 {
        return Err(format!("{tab}: the sizes in one split add up to {given}, more than 100"));
    }
    n.panes.iter().try_for_each(|c| check_node(c, tab))
}

// ── Walking and editing ─────────────────────────────────────────────────────────────

/// Every pane slot in a tab, tiled then floating: (id, cwd, run).
pub fn slots_mut(tab: &mut Tab) -> Vec<(&mut Option<u32>, &mut Option<String>, &mut Option<String>)> {
    fn walk<'a>(n: &'a mut Node, out: &mut Vec<(&'a mut Option<u32>, &'a mut Option<String>, &'a mut Option<String>)>) {
        if n.panes.is_empty() {
            out.push((&mut n.pane, &mut n.cwd, &mut n.run));
        } else {
            for c in &mut n.panes {
                walk(c, out);
            }
        }
    }
    let mut out = Vec::new();
    walk(&mut tab.root, &mut out);
    for f in &mut tab.floating {
        out.push((&mut f.pane, &mut f.cwd, &mut f.run));
    }
    out
}

/// Pane ids in a workspace.
pub fn pane_ids(ws: &Workspace) -> Vec<u32> {
    let mut ws = ws.clone();
    ws.tabs.iter_mut().flat_map(|t| slots_mut(t).into_iter().filter_map(|(id, ..)| *id).collect::<Vec<_>>()).collect()
}

/// Take a pane out of the workspace: its split closes up, an empty tab goes. Returns
/// whether the workspace still has panes.
pub fn remove_pane(ws: &mut Workspace, id: u32) -> bool {
    fn prune(n: &mut Node, id: u32) -> bool {
        // true: this node is now empty
        if n.panes.is_empty() {
            return n.pane == Some(id);
        }
        n.panes.retain_mut(|c| !prune(c, id));
        if n.panes.len() == 1 {
            let only = n.panes.remove(0);
            let size = n.size;
            *n = only;
            n.size = size;
        }
        n.panes.is_empty() && n.pane.is_none() && n.run.is_none() && n.cwd.is_none()
    }
    let mut gone = Vec::new();
    for (i, t) in ws.tabs.iter_mut().enumerate() {
        t.floating.retain(|f| f.pane != Some(id));
        if prune(&mut t.root, id) {
            // A tab always has a tiled pane: a floating one takes the place.
            if t.floating.is_empty() {
                gone.push(i);
            } else {
                let f = t.floating.remove(0);
                t.root = Node { pane: f.pane, cwd: f.cwd, run: f.run, ..Node::default() };
            }
        }
    }
    for &i in gone.iter().rev() {
        ws.tabs.remove(i);
    }
    // Stay on the same tab; if it's the one that went, the next one.
    ws.active -= gone.iter().filter(|i| **i < ws.active).count();
    ws.active = ws.active.min(ws.tabs.len().saturating_sub(1));
    !ws.tabs.is_empty()
}

/// A workspace name is also a file name: letters, digits, `.`, `_`, `-`.
pub fn check_name(name: &str) -> Result<(), String> {
    let ok = !name.is_empty()
        && name.len() <= 64
        && !name.starts_with('.')
        && name.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'));
    if ok {
        Ok(())
    } else {
        Err(format!("\"{name}\" can't be a workspace name: use letters, digits, '.', '_' or '-' (up to 64)"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LAYOUT: &str = r#"
cwd = "~/code/api"
[[tabs]]
name = "dev"
direction = "right"
  [[tabs.panes]]
  run = "npm run dev"
  size = 60
  [[tabs.panes]]
  direction = "down"
    [[tabs.panes.panes]]
    run = "git status"
    [[tabs.panes.panes]]
    cwd = "tests"
  [[tabs.floating]]
  run = "htop"
  x = 60
  y = 10
  width = 35
  height = 50
[[tabs]]
  [[tabs.panes]]
  cwd = "/var/log"
"#;

    fn parse(t: &str) -> Result<Workspace, String> {
        parse_layout(t, Path::new("/Users/neo"), Path::new("/tmp"))
    }

    #[test]
    fn reads_a_layout_file() {
        let mut ws = parse(LAYOUT).unwrap();
        assert_eq!(ws.tabs.len(), 2);
        assert_eq!(ws.tabs[1].name, "tab 2");
        let dev = &mut ws.tabs[0];
        let slots: Vec<(Option<String>, Option<String>)> =
            slots_mut(dev).into_iter().map(|(_, c, r)| (c.clone(), r.clone())).collect();
        assert_eq!(slots, vec![
            (Some("/Users/neo/code/api".into()), Some("npm run dev".into())),
            (Some("/Users/neo/code/api".into()), Some("git status".into())),
            (Some("/Users/neo/code/api/tests".into()), None),
            (Some("/Users/neo/code/api".into()), Some("htop".into())),
        ]);
        // An absolute folder wins; a tab with one pane is that pane.
        let mut t2 = ws.tabs[1].clone();
        assert_eq!(*slots_mut(&mut t2)[0].1, Some("/var/log".into()));
    }

    #[test]
    fn rejects_bad_layouts() {
        assert!(parse("tabs = []").unwrap_err().contains("at least one tab"));
        assert!(parse("[[tabs]]\ncolour = 1").is_err(), "unknown keys are mistakes");
        let over = "[[tabs]]\ndirection = \"right\"\n[[tabs.panes]]\nsize = 70\n[[tabs.panes]]\nsize = 40";
        assert!(parse(over).unwrap_err().contains("more than 100"));
        let float = "[[tabs]]\n[[tabs.floating]]\nx = 80\nwidth = 30";
        assert!(parse(float).unwrap_err().contains("fit in the tab"));
        assert!(parse("[[tabs]]\ncolor = \"mauve\"").unwrap_err().contains("isn't one of red"));
        assert_eq!(parse("[[tabs]]\ncolor = \"red\"").unwrap().tabs[0].color.as_deref(), Some("red"));
        assert!(!serde_json::to_string(&parse("[[tabs]]").unwrap()).unwrap().contains("color"), "older daemons refuse it");
        assert!(parse("[[tabs]]\ndirection = \"down\"").unwrap_err().contains("no panes"));
    }

    #[test]
    fn removing_panes_closes_splits_and_tabs() {
        let mut ws = parse(LAYOUT).unwrap();
        let mut n = 1;
        for t in &mut ws.tabs {
            for (id, ..) in slots_mut(t) {
                *id = Some(n);
                n += 1;
            }
        }
        assert_eq!(pane_ids(&ws), vec![1, 2, 3, 4, 5]);
        // Pane 2's stacked split collapses to pane 3, keeping the split's place.
        assert!(remove_pane(&mut ws, 2));
        assert_eq!(ws.tabs[0].root.panes.len(), 2);
        assert_eq!(ws.tabs[0].root.panes[1].pane, Some(3));
        assert!(remove_pane(&mut ws, 4)); // the floating one
        assert!(ws.tabs[0].floating.is_empty());
        assert!(remove_pane(&mut ws, 5)); // tab 2 goes
        assert_eq!(ws.tabs.len(), 1);
        assert!(remove_pane(&mut ws, 1));
        assert!(!remove_pane(&mut ws, 3), "last pane: workspace empty");
    }

    #[test]
    fn a_floating_pane_takes_an_empty_tabs_place_and_the_shown_tab_stays() {
        let mut ws = parse("[[tabs]]\n[[tabs]]\n[[tabs.floating]]\nrun = \"htop\"\n[[tabs]]").unwrap();
        let mut n = 1;
        for t in &mut ws.tabs {
            for (id, ..) in slots_mut(t) {
                *id = Some(n);
                n += 1;
            }
        }
        ws.active = 1;
        assert!(remove_pane(&mut ws, 2)); // tab 2's tiled pane; 3 floats over it
        assert_eq!((ws.tabs[1].root.pane, ws.tabs[1].root.run.as_deref(), ws.tabs[1].floating.len()), (Some(3), Some("htop"), 0));
        assert!(remove_pane(&mut ws, 1)); // an earlier tab goes
        assert_eq!((ws.tabs.len(), ws.active), (2, 0), "still on the tab with pane 3");
        assert!(remove_pane(&mut ws, 3)); // the shown one goes: the next
        assert_eq!(ws.active, 0);
    }

    #[test]
    fn relative_folders_and_long_commands() {
        let mut ws = parse("cwd = \"/code\"\n[[tabs]]\ncwd = \"api\"\n[[tabs.panes]]\ncwd = \"src\"\n[[tabs.panes]]").unwrap();
        let dirs: Vec<_> = slots_mut(&mut ws.tabs[0]).into_iter().map(|(_, c, _)| c.clone().unwrap()).collect();
        assert_eq!(dirs, ["/code/api/src", "/code/api"]);
        assert!(parse(&format!("[[tabs]]\nrun = \"{}\"", "x".repeat(1001))).unwrap_err().contains("script"));
    }

    #[test]
    fn names_are_safe_file_names() {
        assert!(check_name("api-dev_2.0").is_ok());
        for bad in ["", "../etc", "a/b", ".hidden", "with space", &"x".repeat(65)] {
            assert!(check_name(bad).is_err(), "{bad}");
        }
    }
}

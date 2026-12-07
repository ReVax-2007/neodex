//! Keyboard shortcuts: every action neoDEX has, its default shortcut, and the
//! `[keybindings]` table in config.toml that changes them.
//!
//! ```toml
//! [keybindings]
//! "Cmd+Shift+E" = "split-right"   # another shortcut for an action
//! "Cmd+D" = "none"                # free a shortcut (it then reaches the shell)
//! "Cmd+Left" = "text:\u0001"      # type text: here ^A, start of line
//! ```
//!
//! The menu shows each action's shortcut, and the UI matches key presses against the same
//! list, so a shortcut works whether the menu or the terminal sees it first.

use std::collections::BTreeMap;

use muda::accelerator::Accelerator;
use serde::Serialize;

/// (id, label, default shortcut or "" for none).
pub const ACTIONS: &[(&str, &str, &str)] = &[
    ("new-window", "New Window", "CmdOrCtrl+N"),
    ("new-tab", "New Tab", "CmdOrCtrl+T"),
    ("split-right", "Split Right", "CmdOrCtrl+D"),
    ("split-down", "Split Down", "CmdOrCtrl+Shift+D"),
    ("close", "Close Pane or Tab", "CmdOrCtrl+W"),
    ("reopen", "Reopen Closed Tab", "CmdOrCtrl+Shift+T"),
    ("move-tab-to-window", "Move Tab to New Window", ""),
    ("palette", "Command Palette…", "CmdOrCtrl+Shift+P"),
    ("next-tab", "Next Tab", "CmdOrCtrl+Shift+]"),
    ("prev-tab", "Previous Tab", "CmdOrCtrl+Shift+["),
    ("next-pane", "Next Pane", "CmdOrCtrl+]"),
    ("prev-pane", "Previous Pane", "CmdOrCtrl+["),
    ("pane-left", "Pane on the Left", "CmdOrCtrl+Alt+Left"),
    ("pane-right", "Pane on the Right", "CmdOrCtrl+Alt+Right"),
    ("pane-up", "Pane Above", "CmdOrCtrl+Alt+Up"),
    ("pane-down", "Pane Below", "CmdOrCtrl+Alt+Down"),
    ("resize-left", "Move Divider Left", "CmdOrCtrl+Ctrl+Left"),
    ("resize-right", "Move Divider Right", "CmdOrCtrl+Ctrl+Right"),
    ("resize-up", "Move Divider Up", "CmdOrCtrl+Ctrl+Up"),
    ("resize-down", "Move Divider Down", "CmdOrCtrl+Ctrl+Down"),
    ("equalize", "Equalize Panes", "CmdOrCtrl+Ctrl+0"),
    ("zoom-pane", "Zoom Pane", "CmdOrCtrl+Shift+Enter"),
    ("broadcast", "Broadcast Input to Tab", "CmdOrCtrl+Alt+I"),
    ("find", "Find…", "CmdOrCtrl+F"),
    ("find-next", "Find Next", "CmdOrCtrl+G"),
    ("find-prev", "Find Previous", "CmdOrCtrl+Shift+G"),
    ("copy-output", "Copy Last Command Output", "CmdOrCtrl+Shift+A"),
    ("clear", "Clear Screen and Scrollback", "CmdOrCtrl+K"),
    ("font-bigger", "Bigger Text", "CmdOrCtrl+="),
    ("font-smaller", "Smaller Text", "CmdOrCtrl+-"),
    ("font-reset", "Actual Size", "CmdOrCtrl+0"),
    ("terminal-only", "Terminal Only", "CmdOrCtrl+B"),
    ("secure-input", "Secure Keyboard Entry", ""),
    ("make-default", "Make neoDEX the Default Terminal", ""),
];

pub fn is_action(id: &str) -> bool {
    ACTIONS.iter().any(|(a, ..)| *a == id)
}

/// A shortcut and what it does: an action id or `text:<characters>`.
#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Binding {
    pub keys: String,
    pub action: String,
}

/// Check one `[keybindings]` entry.
pub fn check(keys: &str, action: &str) -> Result<(), String> {
    keys.parse::<Accelerator>()
        .map_err(|e| format!("keybindings: \"{keys}\" isn't a shortcut neoDEX understands ({e})"))?;
    if action == "none" || action.starts_with("text:") || is_action(action) {
        Ok(())
    } else {
        Err(format!(
            "keybindings: \"{action}\" isn't an action (use one of {}, \"none\" or \"text:…\")",
            ACTIONS.iter().map(|(a, ..)| *a).collect::<Vec<_>>().join(", ")
        ))
    }
}

/// The defaults with the user's table applied. Two spellings of one shortcut
/// ("Cmd+D", "CmdOrCtrl+D") are the same shortcut.
pub fn effective(user: &BTreeMap<String, String>) -> Vec<Binding> {
    let mut out: Vec<(Accelerator, Binding)> = Vec::new();
    let mut put = |keys: &str, action: &str| {
        let Ok(acc) = keys.parse::<Accelerator>() else { return };
        out.retain(|(a, _)| *a != acc);
        if action != "none" {
            out.push((acc, Binding { keys: keys.to_string(), action: action.to_string() }));
        }
    };
    for (id, _, keys) in ACTIONS {
        if !keys.is_empty() {
            put(keys, id);
        }
    }
    for (keys, action) in user {
        put(keys, action);
    }
    out.into_iter().map(|(_, b)| b).collect()
}

/// The shortcut the menu shows for `action`: the user's own if they gave one, else the
/// default if it's still bound to it.
pub fn menu_shortcut<'a>(bindings: &'a [Binding], action: &str) -> Option<&'a str> {
    let default = ACTIONS.iter().find(|(a, ..)| *a == action).map(|(_, _, k)| *k);
    let mine: Vec<&Binding> = bindings.iter().filter(|b| b.action == action).collect();
    mine.iter()
        .find(|b| Some(b.keys.as_str()) != default)
        .or_else(|| mine.first())
        .map(|b| b.keys.as_str())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn table(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    #[test]
    fn every_default_shortcut_parses_and_is_unique() {
        let mut seen: Vec<Accelerator> = Vec::new();
        for (id, _, keys) in ACTIONS.iter().filter(|(.., k)| !k.is_empty()) {
            let acc: Accelerator = keys.parse().unwrap_or_else(|e| panic!("{id}: {keys}: {e}"));
            assert!(!seen.contains(&acc), "{id}: {keys} is used twice");
            seen.push(acc);
        }
    }

    #[test]
    fn user_table_adds_rebinds_and_frees() {
        let b = effective(&table(&[("Cmd+Shift+E", "split-right"), ("Cmd+D", "none"), ("Cmd+Left", "text:\u{1}")]));
        assert!(!b.iter().any(|x| x.keys == "CmdOrCtrl+D"), "Cmd+D and CmdOrCtrl+D are one shortcut");
        assert!(b.contains(&Binding { keys: "Cmd+Shift+E".into(), action: "split-right".into() }));
        assert!(b.contains(&Binding { keys: "Cmd+Left".into(), action: "text:\u{1}".into() }));
        assert_eq!(menu_shortcut(&b, "split-right"), Some("Cmd+Shift+E"));
        assert_eq!(menu_shortcut(&b, "new-tab"), Some("CmdOrCtrl+T"));
        assert_eq!(menu_shortcut(&b, "secure-input"), None);
        // A default shortcut taken by another action leaves its old action without one.
        let b = effective(&table(&[("CmdOrCtrl+T", "palette")]));
        assert_eq!(menu_shortcut(&b, "new-tab"), None);
        assert_eq!(menu_shortcut(&b, "palette"), Some("CmdOrCtrl+T"));
    }

    #[test]
    fn checks_entries() {
        assert!(check("Cmd+Shift+E", "split-right").is_ok());
        assert!(check("Cmd+E", "text:hello").is_ok());
        assert!(check("Cmd+E", "none").is_ok());
        assert!(check("Cmd+E", "launch-rockets").unwrap_err().contains("isn't an action"));
        assert!(check("Cmd+Nope", "new-tab").unwrap_err().contains("isn't a shortcut"));
    }
}

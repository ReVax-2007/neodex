// Generated from src-tauri/src/keys.rs (tests/defaultBindings.test.ts checks they match).
// The core sends the real list with the config; this is what the UI uses until then,
// and in the browser preview.

import type { Binding } from "./keys";

/** Every action with its label and default shortcut ("" for none). */
export const ACTIONS: { id: string; label: string; keys: string }[] = [
  { id: "new-window", label: "New Window", keys: "CmdOrCtrl+N" },
  { id: "new-tab", label: "New Tab", keys: "CmdOrCtrl+T" },
  { id: "split-right", label: "Split Right", keys: "CmdOrCtrl+D" },
  { id: "split-down", label: "Split Down", keys: "CmdOrCtrl+Shift+D" },
  { id: "close", label: "Close Pane or Tab", keys: "CmdOrCtrl+W" },
  { id: "reopen", label: "Reopen Closed Tab", keys: "CmdOrCtrl+Shift+T" },
  { id: "move-tab-to-window", label: "Move Tab to New Window", keys: "" },
  { id: "palette", label: "Command Palette…", keys: "CmdOrCtrl+Shift+P" },
  { id: "next-tab", label: "Next Tab", keys: "CmdOrCtrl+Shift+]" },
  { id: "prev-tab", label: "Previous Tab", keys: "CmdOrCtrl+Shift+[" },
  { id: "next-pane", label: "Next Pane", keys: "CmdOrCtrl+]" },
  { id: "prev-pane", label: "Previous Pane", keys: "CmdOrCtrl+[" },
  { id: "pane-left", label: "Pane on the Left", keys: "CmdOrCtrl+Alt+Left" },
  { id: "pane-right", label: "Pane on the Right", keys: "CmdOrCtrl+Alt+Right" },
  { id: "pane-up", label: "Pane Above", keys: "CmdOrCtrl+Alt+Up" },
  { id: "pane-down", label: "Pane Below", keys: "CmdOrCtrl+Alt+Down" },
  { id: "resize-left", label: "Move Divider Left", keys: "CmdOrCtrl+Ctrl+Left" },
  { id: "resize-right", label: "Move Divider Right", keys: "CmdOrCtrl+Ctrl+Right" },
  { id: "resize-up", label: "Move Divider Up", keys: "CmdOrCtrl+Ctrl+Up" },
  { id: "resize-down", label: "Move Divider Down", keys: "CmdOrCtrl+Ctrl+Down" },
  { id: "equalize", label: "Equalize Panes", keys: "CmdOrCtrl+Ctrl+0" },
  { id: "zoom-pane", label: "Zoom Pane", keys: "CmdOrCtrl+Shift+Enter" },
  { id: "broadcast", label: "Broadcast Input to Tab", keys: "CmdOrCtrl+Alt+I" },
  { id: "find", label: "Find…", keys: "CmdOrCtrl+F" },
  { id: "find-next", label: "Find Next", keys: "CmdOrCtrl+G" },
  { id: "find-prev", label: "Find Previous", keys: "CmdOrCtrl+Shift+G" },
  { id: "copy-output", label: "Copy Last Command Output", keys: "CmdOrCtrl+Shift+A" },
  { id: "clear", label: "Clear Screen and Scrollback", keys: "CmdOrCtrl+K" },
  { id: "font-bigger", label: "Bigger Text", keys: "CmdOrCtrl+=" },
  { id: "font-smaller", label: "Smaller Text", keys: "CmdOrCtrl+-" },
  { id: "font-reset", label: "Actual Size", keys: "CmdOrCtrl+0" },
  { id: "terminal-only", label: "Terminal Only", keys: "CmdOrCtrl+B" },
  { id: "secure-input", label: "Secure Keyboard Entry", keys: "" },
  { id: "make-default", label: "Make neoDEX the Default Terminal", keys: "" },
];

export const DEFAULT_BINDINGS: Binding[] = ACTIONS.filter((a) => a.keys).map((a) => ({ keys: a.keys, action: a.id }));

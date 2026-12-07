// Matching key presses against shortcuts written like the menu's ("CmdOrCtrl+Shift+D",
// "Cmd+Left", "Ctrl+`"). Keys are compared by physical key (KeyboardEvent.code), so Shift
// doesn't change which key it is: "Cmd+Shift+]" matches whatever ⇧] types.

export interface Shortcut { meta: boolean; ctrl: boolean; alt: boolean; shift: boolean; code: string }

const NAMED: Record<string, string> = {
  left: "ArrowLeft", right: "ArrowRight", up: "ArrowUp", down: "ArrowDown",
  arrowleft: "ArrowLeft", arrowright: "ArrowRight", arrowup: "ArrowUp", arrowdown: "ArrowDown",
  enter: "Enter", return: "Enter", space: "Space", tab: "Tab", escape: "Escape", esc: "Escape",
  backspace: "Backspace", delete: "Delete", home: "Home", end: "End", pageup: "PageUp", pagedown: "PageDown",
  "=": "Equal", equal: "Equal", "-": "Minus", minus: "Minus", "[": "BracketLeft", bracketleft: "BracketLeft",
  "]": "BracketRight", bracketright: "BracketRight", "`": "Backquote", backquote: "Backquote",
  ";": "Semicolon", semicolon: "Semicolon", "'": "Quote", quote: "Quote", ",": "Comma", comma: "Comma",
  ".": "Period", period: "Period", "/": "Slash", slash: "Slash", "\\": "Backslash", backslash: "Backslash",
};

/** null when the text isn't a shortcut. */
export function parseShortcut(text: string): Shortcut | null {
  const parts = text.split("+").map((p) => p.trim());
  // "Cmd++" style: an empty last part means the key was "+" (Shift+=).
  if (parts.length > 1 && parts.at(-1) === "" && parts.at(-2) === "") { parts.splice(-2, 2, "="); }
  const key = parts.pop();
  if (!key) return null;
  const s: Shortcut = { meta: false, ctrl: false, alt: false, shift: false, code: "" };
  for (const m of parts.map((p) => p.toLowerCase())) {
    if (["cmd", "command", "super", "meta", "cmdorctrl", "commandorcontrol"].includes(m)) s.meta = true;
    else if (m === "ctrl" || m === "control") s.ctrl = true;
    else if (m === "alt" || m === "option") s.alt = true;
    else if (m === "shift") s.shift = true;
    else return null;
  }
  const k = key.toLowerCase();
  if (/^[a-z]$/.test(k)) s.code = `Key${k.toUpperCase()}`;
  else if (/^[0-9]$/.test(k)) s.code = `Digit${k}`;
  else if (/^f([1-9]|1[0-9]|2[0-4])$/.test(k)) s.code = k.toUpperCase();
  else if (NAMED[k]) s.code = NAMED[k];
  else return null;
  return s;
}

export function matches(e: KeyboardEvent, s: Shortcut): boolean {
  return e.code === s.code && e.metaKey === s.meta && e.ctrlKey === s.ctrl && e.altKey === s.alt && e.shiftKey === s.shift;
}

export interface Binding { keys: string; action: string }

/** What a key press is bound to (an action id or "text:…"), if anything. */
export function lookup(e: KeyboardEvent, bindings: { shortcut: Shortcut; action: string }[]): string | null {
  return bindings.find((b) => matches(e, b.shortcut))?.action ?? null;
}

/** Parse a binding list once; unparseable entries are skipped. */
export function compile(list: Binding[]): { shortcut: Shortcut; action: string }[] {
  return list.flatMap((b) => { const s = parseShortcut(b.keys); return s ? [{ shortcut: s, action: b.action }] : []; });
}

/** The menu-style text of a shortcut for hints: "⇧⌘D". */
export function glyphs(text: string): string {
  const s = parseShortcut(text);
  if (!s) return "";
  const key: Record<string, string> = {
    ArrowLeft: "←", ArrowRight: "→", ArrowUp: "↑", ArrowDown: "↓", Enter: "↩", Space: "Space", Tab: "⇥", Escape: "esc",
    Backspace: "⌫", Delete: "⌦", Equal: "=", Minus: "-", BracketLeft: "[", BracketRight: "]", Backquote: "`",
    Semicolon: ";", Quote: "'", Comma: ",", Period: ".", Slash: "/", Backslash: "\\",
  };
  const k = key[s.code] ?? s.code.replace(/^(Key|Digit)/, "");
  return `${s.ctrl ? "⌃" : ""}${s.alt ? "⌥" : ""}${s.shift ? "⇧" : ""}${s.meta ? "⌘" : ""}${k}`;
}

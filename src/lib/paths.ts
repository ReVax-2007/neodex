// File paths in terminal output, for ⌘-click: `src/lib/foo.ts:42:7`, `~/notes.md`, `/etc/hosts`.
// Only candidates here; the terminal asks the core which ones exist before making links.

export interface FoundPath {
  /** Columns of the whole match, line number included (end exclusive). */
  start: number;
  end: number;
  text: string;
  /** The path without `:line[:col]`. */
  path: string;
  line?: number;
}

const TOKEN = /[\w.@+~/-]+(?::(\d+)(?::\d+)?)?/g;
const MAX = 30;

export function findPaths(text: string): FoundPath[] {
  const out: FoundPath[] = [];
  for (const m of text.matchAll(TOKEN)) {
    let raw = m[0];
    const start = m.index ?? 0;
    // Part of a URL (https://…, git@host:…) is the web-links addon's business.
    if (text[start - 1] === ":" || raw.startsWith("//") || /:\/\//.test(text.slice(Math.max(0, start - 3), start + 3))) continue;
    let line: number | undefined;
    let path = raw;
    if (m[1]) { line = Number(m[1]); path = raw.slice(0, raw.indexOf(":")); }
    // Sentence punctuation stuck to the end isn't part of the path.
    const trimmed = path.replace(/[.,]+$/, "");
    if (!line && trimmed !== path) raw = path = trimmed;
    // A slash or a file extension with a letter in it; not ".", "..", "1.2.3" or "--flag".
    if (path.length < 2 || path.startsWith("-") || /^\.+$/.test(path)) continue;
    if (!path.includes("/") && !/\.[A-Za-z][\w-]{0,9}$/.test(path)) continue;
    out.push({ start, end: start + raw.length, text: raw, path, line });
    if (out.length >= MAX) break;
  }
  return out;
}

/** An absolute path for `p`, relative to `base` (the pane's folder); `~` is `home`. */
export function resolvePath(p: string, base: string, home: string): string {
  if (p === "~" || p.startsWith("~/")) p = home + p.slice(1);
  else if (!p.startsWith("/")) p = `${base.replace(/\/$/, "")}/${p}`;
  // Fold "." and ".." so the core and the tab see one canonical path.
  const parts: string[] = [];
  for (const s of p.split("/")) {
    if (!s || s === ".") continue;
    if (s === "..") parts.pop();
    else parts.push(s);
  }
  return "/" + parts.join("/");
}

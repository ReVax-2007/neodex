import { invoke } from "@tauri-apps/api/core";
import { THEMES, applyCss, type Theme } from "./themes";

const THEME_KEY = "neodex.theme";

function savedTheme(): Theme {
  let id: string | null = null;
  try { id = localStorage.getItem(THEME_KEY); } catch { /* storage unavailable */ }
  return THEMES.find((t) => t.id === id) ?? THEMES[0];
}

export const ui = $state({ theme: savedTheme(), tab: "terminal" });
applyCss(ui.theme);

export function setTheme(id: string) {
  const t = THEMES.find((t) => t.id === id);
  if (!t) return;
  ui.theme = t;
  applyCss(t);
  try { localStorage.setItem(THEME_KEY, id); } catch { /* ignore */ }
}

/** The active terminal session: its PTY id and the shell's working directory. */
export const session = $state({ id: undefined as number | undefined, cwd: "", tick: 0 });

export function sendInput(data: string) {
  if (session.id !== undefined) invoke("pty_write", { id: session.id, data }).catch(() => {});
}

/**
 * `cd` the shell to `path`, as if typed. Refused (returns false) while another program
 * (vim, less, an agent…) is in the foreground, since the keystrokes would go to it.
 * ^E^U first clears anything half-typed at the prompt so it isn't run along with the cd.
 */
export function changeDir(path: string): Promise<boolean> {
  return runCommand(`cd -- ${shellQuote(path)}`);
}

/** Run a command line at the shell prompt, as if typed; refused while a program is in the foreground (see changeDir). */
export async function runCommand(line: string): Promise<boolean> {
  const id = session.id;
  if (id === undefined) return false;
  const busy = await invoke<boolean>("pty_busy", { id }).catch(() => true);
  if (busy || id !== session.id) return false;
  sendInput(`\x05\x15${line}\r`);
  return true;
}

/** Quote a path for POSIX shells. */
export function shellQuote(s: string): string {
  return `'${s.replaceAll("'", `'\\''`)}'`;
}

/** Quote a path only when the shell needs it (like Terminal.app's drag & drop). */
export function shellArg(s: string): string {
  return /^[\w@%+=:,./-]+$/.test(s) ? s : shellQuote(s);
}

/** Type file paths into the terminal at the cursor, as if dragged into Terminal.app. */
export function insertPaths(paths: string[]) {
  if (!paths.length) return;
  ui.tab = TERMINAL_TAB;
  sendInput(paths.map(shellArg).join(" ") + " ");
}

// ── Center area tabs: the terminal, tasks, and any files opened in the viewer ──
export const TERMINAL_TAB = "terminal";
export const TASKS_TAB = "tasks";

/**
 * `dirty`: open files with unsaved edits. `confirming`: a dirty file whose close was
 * requested once; a second request discards the edits (window.confirm() is a no-op in
 * the macOS webview, so confirmation happens in the UI).
 */
export const tabs = $state<{ files: string[]; dirty: string[]; confirming: string | null }>({ files: [], dirty: [], confirming: null });

/** Save functions of the open file viewers, for "Save all" when quitting. Each resolves true once its file has no unsaved edits. */
export const savers = new Map<string, () => Promise<boolean>>();

/** Set while the "unsaved changes" prompt shown on ⌘Q / window close is open. */
export const quit = $state({ asking: false });

export function openFile(path: string) {
  if (!tabs.files.includes(path)) tabs.files.push(path);
  ui.tab = path;
}

export function setDirty(path: string, dirty: boolean) {
  if (tabs.confirming === path) tabs.confirming = null;
  if (tabs.dirty.includes(path) === dirty) return;
  tabs.dirty = dirty ? [...tabs.dirty, path] : tabs.dirty.filter((p) => p !== path);
  // While anything is unsaved, the shell exiting must not quit the app.
  invoke("set_unsaved", { unsaved: tabs.dirty.length > 0 }).catch(() => {});
}

/** Close a tab; with unsaved edits the first request only asks for confirmation. */
export function requestClose(path: string) {
  if (tabs.dirty.includes(path) && tabs.confirming !== path) {
    ui.tab = path;
    tabs.confirming = path;
    return;
  }
  closeFile(path);
}

export function closeFile(path: string) {
  const i = tabs.files.indexOf(path);
  if (i < 0) return;
  tabs.files.splice(i, 1);
  setDirty(path, false);
  if (ui.tab === path) ui.tab = tabs.files[Math.min(i, tabs.files.length - 1)] ?? TERMINAL_TAB;
}

/** In-app drag of a file from the file panel (HTML5 drag events don't reach the page on macOS). */
export const drag = $state<{ path: string | null; x: number; y: number }>({ path: null, x: 0, y: 0 });

import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import type { Terminal } from "@xterm/xterm";
import { TERMINAL_TAB, requestClose, tabs as fileTabs, ui } from "./state.svelte";
import { visit } from "./places.svelte";
import { confirm } from "./confirm.svelte";

// Terminal tabs and split panes. A tab's layout is a tree of splits; every pane is rendered
// flat (keyed by id) and positioned from the tree, so splitting or closing a neighbour never
// remounts a pane and its shell keeps running.

export type Dir = "row" | "col"; // row: side by side (split right); col: stacked (split down)
export type Layout = { pane: number } | { dir: Dir; ratio: number; a: Layout; b: Layout };
/** done: a command finished while you weren't looking; attention: bell or agent notification. */
export type Alert = "done" | "attention" | null;

export interface Pane {
  id: number;
  cwd: string;
  /** Directory to start the shell in (null: where neoDEX was launched). */
  startCwd: string | null;
  /** Command to type once the shell is up (CLI `split -- cmd`). */
  run: string | null;
  pty?: number;
  /** Foreground program, null at the prompt. */
  program: string | null;
  startedAt: number;
  alert: Alert;
  note: string;
  unread: boolean;
  /** Title a program set (OSC 0 / 2): vim's file, ssh's host, your shell theme's title. */
  title: string;
  /** The foreground program's command line (for `ssh host` profiles), null at the prompt. */
  command: string[] | null;
  /** A matching profile's tab colour. */
  tabColor: string | null;
  /** Shell session moved here from another window: attach to it instead of starting one. */
  adopt?: number;
}
/** zoomed: a pane shown over the whole tab (⌘⇧↩), until toggled off, split or left.
 *  broadcast: what you type goes to every pane in the tab (⌥⌘I). */
export interface TermTab { id: number; name: string; layout: Layout; focus: number; zoomed?: number | null; broadcast?: boolean }

export const terms = $state({
  tabs: [] as TermTab[],
  active: 0,
  panes: {} as Record<number, Pane>,
  /** Recently visited directories, newest first (command palette). */
  recent: [] as string[],
  ready: false,
});

/** A mounted pane's xterm and what the app can ask of it. */
export interface PaneView {
  term: Terminal;
  focus(): void;
  /** Open (or re-focus) the find bar. */
  find(): void;
  /** Next (1) / previous (-1) match; opens the find bar when there's nothing to search for. */
  findStep(dir: 1 | -1): void;
  /** The last ~1000 lines, serialized for the next launch ("" when empty). */
  scrollback(): string;
  /** When the pane last printed something (ms), to keep the busiest panes' scrollback. */
  activeAt(): number;
  /** Moving to another window: hold the shell's output in the core, and hand over the
   *  session and the screen as it is (null: no shell yet). */
  detach(): Promise<{ pty: number; screen: string } | null>;
  /** ⌘K: clear the screen and scrollback. */
  clear(): void;
  /** ⇧⌘A: copy the last command's output (needs shell integration). */
  copyLastOutput(): void;
}

/** Live xterm instances, for capture / focus / typing. Not reactive. */
export const views = new Map<number, PaneView>();

// ── Windows ──
// Every window runs this UI. "main" is the first window: it alone saves the session and
// scrollback for the next launch. Pane ids are unique across windows (window wN counts from
// N million), so a tab moved to another window keeps its ids, and $NEODEX_PANE in its shells
// still names it.
const label = (() => { try { return getCurrentWindow().label; } catch { return "main"; } })();
export const isMainWindow = label === "main";
let nextId = isMainWindow ? 1 : Number(label.slice(1)) * 1_000_000 + 1;

export const activeTab = () => terms.tabs.find((t) => t.id === terms.active);
export const tabOf = (pane: number) => terms.tabs.find((t) => leaves(t.layout).includes(pane));
export const focusedPane = (): Pane | undefined => {
  const t = activeTab();
  return t ? terms.panes[t.focus] : undefined;
};

export function leaves(l: Layout): number[] {
  return "pane" in l ? [l.pane] : [...leaves(l.a), ...leaves(l.b)];
}

/** Pane and divider rectangles, in percent of the tab area. */
export interface Rect { x: number; y: number; w: number; h: number }
export function geometry(l: Layout, r: Rect = { x: 0, y: 0, w: 100, h: 100 }) {
  const panes: (Rect & { id: number })[] = [];
  const dividers: (Rect & { node: Exclude<Layout, { pane: number }>; area: Rect })[] = [];
  const walk = (n: Layout, r: Rect) => {
    if ("pane" in n) return void panes.push({ id: n.pane, ...r });
    if (n.dir === "row") {
      const w = r.w * n.ratio;
      walk(n.a, { ...r, w });
      walk(n.b, { ...r, x: r.x + w, w: r.w - w });
      dividers.push({ node: n, area: r, x: r.x + w, y: r.y, w: 0, h: r.h });
    } else {
      const h = r.h * n.ratio;
      walk(n.a, { ...r, h });
      walk(n.b, { ...r, y: r.y + h, h: r.h - h });
      dividers.push({ node: n, area: r, x: r.x, y: r.y + h, w: r.w, h: 0 });
    }
  };
  walk(l, r);
  return { panes, dividers };
}

const basename = (p: string) => p.replace(/\/+$/, "").split("/").pop() || "/";
/** The home folder, as seen in the panes' folders ("" until a pane reports one under /Users). */
export const home = () => Object.values(terms.panes).map((p) => p.cwd.match(/^\/Users\/[^/]+/)?.[0]).find(Boolean) ?? "";
export const pretty = (p: string) => { const h = home(); return h && p.startsWith(h) ? "~" + p.slice(h.length) : p; };

/** What a tab shows: its name, else the focused pane's program or folder. */
export function tabTitle(t: TermTab): string {
  if (t.name) return t.name;
  const p = terms.panes[t.focus];
  return p?.title || (p?.program ?? (p?.cwd ? basename(p.cwd) : "shell"));
}

/** The most urgent state among a tab's panes, for its badge. */
export function tabState(t: TermTab): "attention" | "done" | "running" | "unread" | null {
  const ps = leaves(t.layout).map((id) => terms.panes[id]).filter(Boolean);
  if (ps.some((p) => p.alert === "attention")) return "attention";
  if (ps.some((p) => p.alert === "done")) return "done";
  if (ps.some((p) => p.program)) return "running";
  if (ps.some((p) => p.unread)) return "unread";
  return null;
}

export const isVisible = (pane: number) => ui.tab === TERMINAL_TAB && tabOf(pane)?.id === terms.active;
/** The pane the user is looking at and typing into (window focused). */
export const isWatched = (pane: number) => isVisible(pane) && activeTab()?.focus === pane && document.hasFocus();

function newPane(startCwd: string | null, run: string | null = null): number {
  const id = nextId++;
  terms.panes[id] = { id, cwd: startCwd ?? "", startCwd, run, program: null, startedAt: 0, alert: null, note: "", unread: false, title: "", command: null, tabColor: null };
  return id;
}

export function newTab(cwd: string | null = focusedPane()?.cwd || null, run: string | null = null, activate = true): number {
  const pane = newPane(cwd, run);
  terms.tabs.push({ id: pane, name: "", layout: { pane }, focus: pane });
  if (activate) { terms.active = pane; ui.tab = TERMINAL_TAB; }
  return pane;
}

/** Split `pane`; the new pane opens beside it in the same folder. Returns its id. */
export function split(pane: number, dir: Dir, run: string | null = null, focus = true): number | null {
  const tab = tabOf(pane);
  if (!tab) return null;
  const id = newPane(terms.panes[pane]?.cwd || null, run);
  const replace = (n: Layout): Layout =>
    "pane" in n ? (n.pane === pane ? { dir, ratio: 0.5, a: n, b: { pane: id } } : n) : { ...n, a: replace(n.a), b: replace(n.b) };
  tab.layout = replace(tab.layout);
  tab.zoomed = null;
  if (focus) focusPane(id);
  return id;
}

/** Remove a pane (its component kills the shell when it unmounts). */
export function closePane(pane: number) {
  const tab = tabOf(pane);
  if (!tab) return;
  const remove = (n: Layout): Layout | null => {
    if ("pane" in n) return n.pane === pane ? null : n;
    const a = remove(n.a), b = remove(n.b);
    return a && b ? { ...n, a, b } : a ?? b;
  };
  const rest = remove(tab.layout);
  const cwd = terms.panes[pane]?.cwd || null;
  remember(cwd, rest ? "" : tab.name);
  delete terms.panes[pane];
  forgetScrollback(pane);
  tab.zoomed = null;
  if (rest) {
    tab.layout = rest;
    if (tab.focus === pane) tab.focus = leaves(rest)[0];
  } else {
    const i = terms.tabs.indexOf(tab);
    terms.tabs.splice(i, 1);
    if (terms.active === tab.id) terms.active = terms.tabs[Math.min(i, terms.tabs.length - 1)]?.id ?? 0;
  }
  if (!terms.tabs.length) windowEmpty(cwd);
}

/** The window's last tab closed. With other windows open, this one closes; the last window
 *  keeps a fresh shell instead (the core quits when the last shell exits, unless files are
 *  unsaved: then this tab keeps neoDEX usable). */
async function windowEmpty(cwd: string | null) {
  if (!(await invoke<boolean>("window_close_if_others").catch(() => false)) && !terms.tabs.length) newTab(cwd);
}

// ── Moving a tab to a new window ──
/** Panes whose shells are moving to another window: unmounting them mustn't kill the shell. */
export const moving = new Set<number>();

/** What a new window needs to show a moved tab: its layout, and per pane the shell session,
 *  folder, title and screen. */
export interface MovedTab {
  name: string;
  layout: Layout;
  focus: number;
  panes: { id: number; pty: number; cwd: string; title: string; screen: string }[];
}

/** Put a tab in a window of its own (at screen point x, y when dragged out). Its shells keep
 *  running; nothing is lost while it moves. */
export async function moveTabToNewWindow(id: number, at?: { x: number; y: number }) {
  const tab = terms.tabs.find((t) => t.id === id);
  // The window's only tab already has a window of its own.
  if (!tab || terms.tabs.length < 2) return;
  const ids = leaves(tab.layout);
  const panes: MovedTab["panes"] = [];
  for (const p of ids) {
    const d = await views.get(p)?.detach().catch(() => null);
    if (!d) continue;
    const pane = terms.panes[p];
    panes.push({ id: p, pty: d.pty, cwd: pane?.cwd ?? "", title: pane?.title ?? "", screen: d.screen });
  }
  if (!panes.length) return;
  const payload: MovedTab = { name: tab.name, layout: $state.snapshot(tab.layout), focus: tab.focus, panes };
  for (const p of panes) moving.add(p.id);
  // Gone from here without "close anyway?" or reopen history: the shells live on there.
  const i = terms.tabs.indexOf(tab);
  terms.tabs.splice(i, 1);
  for (const p of ids) { delete terms.panes[p]; forgetScrollback(p); }
  if (terms.active === id && terms.tabs.length) selectTab(terms.tabs[Math.min(i, terms.tabs.length - 1)].id);
  await invoke("window_new", { payload: { tab: payload }, x: at?.x ?? null, y: at?.y ?? null })
    .catch((e) => console.error("window_new", e));
}

/** What a new window opens with: a moved tab, or a shell in `cwd`. */
export type WindowStart = { tab?: MovedTab; cwd?: string | null };

/** ⌘N: a new window with a shell in the focused pane's folder. */
export function newWindow() {
  const start: WindowStart = { cwd: focusedPane()?.cwd || null };
  invoke("window_new", { payload: start, x: null, y: null }).catch((e) => console.error("window_new", e));
}

/** A new window: show the tab moved here. */
export function adoptTab(m: MovedTab) {
  for (const p of m.panes) {
    terms.panes[p.id] = {
      id: p.id, cwd: p.cwd, startCwd: p.cwd || null, run: null, program: null, startedAt: 0, alert: null, note: "",
      unread: false, title: p.title, command: null, tabColor: null, adopt: p.pty,
    };
    if (p.screen) restored.set(p.id, p.screen);
  }
  // Panes without a shell yet didn't come along: drop them from the layout.
  const keep = (n: Layout): Layout | null => {
    if ("pane" in n) return terms.panes[n.pane] ? n : null;
    const a = keep(n.a), b = keep(n.b);
    return a && b ? { ...n, a, b } : a ?? b;
  };
  const layout = keep(m.layout);
  if (!layout) return;
  const focus = terms.panes[m.focus] ? m.focus : leaves(layout)[0];
  terms.tabs.push({ id: focus, name: m.name, layout, focus });
  focusPane(focus);
  terms.ready = true;
}

// ── Reopen closed tab (⇧⌘T): the folder and name of recently closed panes and tabs ──
const closed: { cwd: string | null; name: string }[] = [];
function remember(cwd: string | null, name: string) {
  closed.push({ cwd, name });
  if (closed.length > 20) closed.shift();
}
export const canReopen = () => closed.length > 0;
/** Open the most recently closed pane or tab again, as a new tab in its folder. */
export function reopenClosed() {
  const c = closed.pop();
  if (!c) return;
  const id = newTab(c.cwd);
  const tab = terms.tabs.find((t) => t.id === id);
  if (tab) tab.name = c.name;
  focusPane(id);
}

/** Programs running in these panes, for "close anyway?". */
const runningIn = (panes: number[]) => panes.map((id) => terms.panes[id]?.program).filter((p): p is string => !!p);

/** Ask before closing panes with a program running in them (vim, a build, an agent…). */
async function okToClose(panes: number[], what: string): Promise<boolean> {
  const progs = runningIn(panes);
  if (!progs.length) return true;
  return confirm({
    title: `Close ${what}?`,
    detail: `${progs.join(", ")} ${progs.length === 1 ? "is" : "are"} still running and will be stopped.`,
    ok: `Close ${what}`,
    danger: true,
  });
}

/** Closing this window (others stay open): ask about running programs and unsaved files. */
export async function okToCloseWindow(): Promise<boolean> {
  if (!(await okToClose(Object.keys(terms.panes).map(Number), "window"))) return false;
  const dirty = fileTabs.dirty.length;
  return !dirty || confirm({
    title: "Close window?",
    detail: `${dirty} file${dirty === 1 ? " has" : "s have"} unsaved changes that will be lost.`,
    ok: "Close Without Saving",
    danger: true,
  });
}

/** Drag a tab to another place in the strip. */
export function moveTab(from: number, to: number) {
  if (from === to || from < 0 || to < 0 || from >= terms.tabs.length || to >= terms.tabs.length) return;
  const [t] = terms.tabs.splice(from, 1);
  terms.tabs.splice(to, 0, t);
}

/** Close a whole tab and its shells (asking first if programs are running in it). */
export async function closeTab(id: number) {
  const tab = terms.tabs.find((t) => t.id === id);
  if (!tab || !(await okToClose(leaves(tab.layout), "tab"))) return;
  const i = terms.tabs.indexOf(tab);
  remember(terms.panes[tab.focus]?.cwd || null, tab.name);
  for (const p of leaves(tab.layout)) { delete terms.panes[p]; forgetScrollback(p); }
  terms.tabs.splice(i, 1);
  if (!terms.tabs.length) windowEmpty(null);
  else if (terms.active === id) selectTab(terms.tabs[Math.min(i, terms.tabs.length - 1)].id);
}

/** Notifications waiting in a tab's panes. */
export const tabNotes = (t: TermTab) => leaves(t.layout).map((id) => terms.panes[id]?.note).filter(Boolean);

export function focusPane(pane: number) {
  const tab = tabOf(pane);
  if (!tab) return;
  if (tab.zoomed != null && tab.zoomed !== pane) tab.zoomed = null;
  terms.active = tab.id;
  tab.focus = pane;
  ui.tab = TERMINAL_TAB;
  clearSeen(pane);
  queueMicrotask(() => views.get(pane)?.focus());
}

/** A pane you're now looking at has nothing left to tell you. */
export function clearSeen(pane: number) {
  const p = terms.panes[pane];
  if (p) { p.alert = null; p.note = ""; p.unread = false; }
}

export function selectTab(id: number) {
  const t = terms.tabs.find((x) => x.id === id);
  if (t) focusPane(t.focus);
}

/** ⌘W: close the file tab, or the focused pane; on the very last pane, quit (asking about unsaved files). */
export async function closeCurrent() {
  if (ui.tab !== TERMINAL_TAB) {
    if (fileTabs.files.includes(ui.tab)) requestClose(ui.tab);
    return;
  }
  const p = focusedPane();
  if (!p || !(await okToClose([p.id], "pane"))) return;
  if (Object.keys(terms.panes).length > 1) closePane(p.id);
  else if (!(await invoke<boolean>("window_close_if_others").catch(() => false))) invoke("quit_request").catch(() => {});
}

type Arrow = "left" | "right" | "up" | "down";

/** ⌥⌘arrow: focus the pane beside the focused one, judged by where they sit on screen. */
export function focusDir(dir: Arrow) {
  const t = activeTab();
  if (!t) return;
  const panes = geometry(t.layout).panes;
  const cur = panes.find((p) => p.id === t.focus);
  if (!cur) return;
  const horiz = dir === "left" || dir === "right";
  const sign = dir === "left" || dir === "up" ? -1 : 1;
  const cx = cur.x + cur.w / 2, cy = cur.y + cur.h / 2;
  let best: { id: number; d: number } | null = null;
  for (const p of panes) {
    if (p.id === cur.id) continue;
    // Must lie in that direction and overlap on the other axis.
    const ahead = horiz
      ? sign < 0 ? p.x + p.w <= cur.x + 0.01 : p.x >= cur.x + cur.w - 0.01
      : sign < 0 ? p.y + p.h <= cur.y + 0.01 : p.y >= cur.y + cur.h - 0.01;
    const overlap = horiz ? p.y < cur.y + cur.h && p.y + p.h > cur.y : p.x < cur.x + cur.w && p.x + p.w > cur.x;
    if (!ahead || !overlap) continue;
    const d = Math.hypot(p.x + p.w / 2 - cx, p.y + p.h / 2 - cy);
    if (!best || d < best.d) best = { id: p.id, d };
  }
  if (best) focusPane(best.id);
}

/** ⌃⌘arrow: move the nearest divider on that axis around the focused pane. */
export function resizePane(dir: Arrow) {
  const t = activeTab();
  if (!t) return;
  const axis: Dir = dir === "left" || dir === "right" ? "row" : "col";
  const by = dir === "left" || dir === "up" ? -0.05 : 0.05;
  // The innermost split of that axis that contains the focused pane.
  const find = (n: Layout): Exclude<Layout, { pane: number }> | null => {
    if ("pane" in n) return null;
    const inner = find(n.a) ?? find(n.b);
    if (inner) return inner;
    return n.dir === axis && leaves(n).includes(t.focus) ? n : null;
  };
  const node = find(t.layout);
  if (node) node.ratio = Math.min(0.85, Math.max(0.15, node.ratio + by));
}

/** Give every pane in the active tab an equal share of its row or column. */
export function equalize() {
  const t = activeTab();
  if (!t) return;
  const weight = (n: Layout, dir: Dir): number => ("pane" in n || n.dir !== dir ? 1 : weight(n.a, dir) + weight(n.b, dir));
  const walk = (n: Layout) => {
    if ("pane" in n) return;
    const a = weight(n.a, n.dir), b = weight(n.b, n.dir);
    n.ratio = a / (a + b);
    walk(n.a); walk(n.b);
  };
  walk(t.layout);
}

/** ⌥⌘I: send what you type to every pane in the tab, or stop. */
export function toggleBroadcast() {
  const t = activeTab();
  if (t && leaves(t.layout).length > 1) t.broadcast = !t.broadcast;
}

/** ⌘⇧↩: show the focused pane over its whole tab, or put it back. */
export function toggleZoom() {
  const t = activeTab();
  if (!t || leaves(t.layout).length < 2) return;
  t.zoomed = t.zoomed === t.focus ? null : t.focus;
  focusPane(t.focus);
}

/** Next / previous pane in the active tab (⌘] / ⌘[). */
export function cyclePane(by: number) {
  const t = activeTab();
  if (!t) return;
  const ids = leaves(t.layout);
  focusPane(ids[(ids.indexOf(t.focus) + by + ids.length) % ids.length]);
}

export function noteDir(dir: string) {
  if (!dir) return;
  visit(dir);
  terms.recent = [dir, ...terms.recent.filter((d) => d !== dir)].slice(0, 20);
}

// ── Persistence: layout and folders survive relaunch (shells start fresh) ──
const KEY = "neodex.terms";
interface Saved { tabs: { name: string; layout: Layout; focus: number }[]; cwds: Record<number, string>; active: number; recent: string[] }

export function snapshot(): string {
  const cwds: Record<number, string> = {};
  for (const p of Object.values(terms.panes)) cwds[p.id] = p.cwd;
  const s: Saved = {
    tabs: terms.tabs.map((t) => ({ name: t.name, layout: t.layout, focus: t.focus })),
    cwds,
    active: terms.tabs.findIndex((t) => t.id === terms.active),
    recent: terms.recent,
  };
  return JSON.stringify(s);
}

export function save(json: string) {
  if (!isMainWindow) return;
  try { localStorage.setItem(KEY, json); } catch { /* storage unavailable */ }
  saveScrollback();
}

/** Restore the saved tabs; make sure one pane is in `startDir` and focus it. */
export function restore(startDir: string) {
  let saved: Saved | null = null;
  try { saved = JSON.parse(localStorage.getItem(KEY) ?? "null"); } catch { /* corrupt: start fresh */ }
  terms.recent = saved?.recent ?? [];
  // Scrollback is keyed by pane id, and panes get new ids here: hand each new pane its old
  // output, then store it again under the new ids.
  let output: Record<string, string> = {};
  try { output = JSON.parse(localStorage.getItem(SCROLLBACK_KEY) ?? "{}") ?? {}; } catch { /* corrupt: drop it */ }
  for (const t of saved?.tabs ?? []) {
    const ids = new Map<number, number>();
    const rebuild = (n: Layout): Layout => {
      if ("pane" in n) {
        const id = newPane(saved!.cwds[n.pane] || null);
        if (typeof output[n.pane] === "string") restored.set(id, output[n.pane]);
        ids.set(n.pane, id);
        return { pane: id };
      }
      return { dir: n.dir, ratio: n.ratio, a: rebuild(n.a), b: rebuild(n.b) };
    };
    const layout = rebuild(t.layout);
    const focus = ids.get(t.focus) ?? leaves(layout)[0];
    terms.tabs.push({ id: focus, name: t.name, layout, focus });
  }
  const here = Object.values(terms.panes).find((p) => p.cwd === startDir);
  if (here) focusPane(here.id);
  else newTab(startDir);
  terms.ready = true;
  saveScrollback(true);
}

// ── Scrollback: each pane's recent output comes back on relaunch, above the new shell ──
const SCROLLBACK_KEY = "neodex.scrollback";
/** Total kept across panes, in bytes (UTF-16, as WebKit counts localStorage). */
const SCROLLBACK_BUDGET = 2 * 1024 * 1024;
/** Saved output for panes restored this launch, until their terminal takes it. */
const restored = new Map<number, string>();
let scrollbackChanged = false;
let forgetTimer: ReturnType<typeof setTimeout> | undefined;

/** The saved output for a pane, once (its terminal writes it before the shell starts). */
export function takeRestored(pane: number): string | undefined {
  const s = restored.get(pane);
  restored.delete(pane);
  return s;
}

/** A pane printed something: its scrollback needs saving again. */
export function noteOutput() { scrollbackChanged = true; }

/** A closed pane's output is dropped from storage (soon, batched with other closes). */
function forgetScrollback(pane: number) {
  restored.delete(pane);
  scrollbackChanged = true;
  clearTimeout(forgetTimer);
  forgetTimer = setTimeout(() => saveScrollback(), 1000);
}

/** Store every open pane's recent output, busiest panes first, within the budget; the least
 *  recently active panes lose theirs first. Does nothing if no pane printed since last time,
 *  unless `force`. */
export function saveScrollback(force = false) {
  if (!isMainWindow || !terms.ready || (!scrollbackChanged && !force)) return;
  scrollbackChanged = false;
  const items: { id: number; at: number; data: string }[] = [];
  for (const id of Object.keys(terms.panes).map(Number)) {
    const v = views.get(id);
    const data = v ? v.scrollback() : restored.get(id); // not mounted yet: keep what it had
    if (data) items.push({ id, at: v ? v.activeAt() : 0, data });
  }
  items.sort((a, b) => b.at - a.at);
  const out: Record<number, string> = {};
  let used = 0;
  for (const it of items) {
    if (used + it.data.length * 2 > SCROLLBACK_BUDGET) break;
    used += it.data.length * 2;
    out[it.id] = it.data;
  }
  try { localStorage.setItem(SCROLLBACK_KEY, JSON.stringify(out)); } catch { /* full or unavailable */ }
}

// ── Terminal font size (⌘= / ⌘- / ⌘0), shared by every pane ──
const FONT_KEY = "neodex.fontSize";
export const FONT_DEFAULT = 13;
const FONT_MIN = 9, FONT_MAX = 24;
const clampFont = (n: number) => Math.min(FONT_MAX, Math.max(FONT_MIN, Math.round(n)));

export const DEFAULT_FAMILY = '"SF Mono", "JetBrains Mono", Menlo, "Symbols Nerd Font Mono", monospace';

export const termFont = $state({
  /** What ⌘0 returns to: 13, or the config file's font-size. */
  base: FONT_DEFAULT,
  family: DEFAULT_FAMILY,
  size: (() => {
    try {
      const n = Number(localStorage.getItem(FONT_KEY));
      return n ? clampFont(n) : FONT_DEFAULT;
    } catch { return FONT_DEFAULT; }
  })(),
});

/** Terminal behaviour from the config file (cursor, scrollback, clipboard, keys). */
export const termOpts = $state({
  cursorStyle: "block" as "block" | "bar" | "underline",
  cursorBlink: true,
  scrollback: 10_000,
  copyOnSelect: false,
  optionAsAlt: true,
  pasteProtection: true,
  notifications: true,
  /** Window background opacity (config background-opacity). */
  opacity: 1,
  ligatures: false,
});

/** From the config file: its font-size becomes the size and what ⌘0 returns to. */
export function setConfigFont(family: string | null | undefined, size: number | null | undefined) {
  termFont.family = family ? `"${family.replace(/"/g, "")}", ${DEFAULT_FAMILY}` : DEFAULT_FAMILY;
  const base = size ? clampFont(size) : FONT_DEFAULT;
  if (base !== termFont.base) { termFont.base = base; termFont.size = base; }
}

/** Change the size by `by` points, or back to the default with 0. */
export function zoomFont(by: number) {
  termFont.size = by === 0 ? termFont.base : clampFont(termFont.size + by);
  try { localStorage.setItem(FONT_KEY, String(termFont.size)); } catch { /* storage unavailable */ }
}

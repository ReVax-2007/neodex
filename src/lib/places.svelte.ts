import { invoke } from "@tauri-apps/api/core";

// Folders you pin, folders you visit often (counted as shells `cd` into them), and the
// installed apps that can open a folder (Finder, editors, IDEs, Git clients, terminals).

export interface FolderApp { name: string; path: string }
interface Visit { n: number; last: number }

const KEY = "neodex.places";

function load(): { pinned: string[]; visits: Record<string, Visit>; lastApp: string | null } {
  try {
    const s = JSON.parse(localStorage.getItem(KEY) ?? "null");
    if (s && Array.isArray(s.pinned) && typeof s.visits === "object") return { pinned: s.pinned, visits: s.visits, lastApp: s.lastApp ?? null };
  } catch { /* corrupt or unavailable: start fresh */ }
  return { pinned: [], visits: {}, lastApp: null };
}

export const places = $state({ ...load(), apps: [] as FolderApp[] });

function persist() {
  try {
    localStorage.setItem(KEY, JSON.stringify({ pinned: places.pinned, visits: places.visits, lastApp: places.lastApp }));
  } catch { /* ignore */ }
}

const MAX_TRACKED = 300;

export function visit(dir: string) {
  if (!dir) return;
  const v = places.visits[dir];
  places.visits[dir] = { n: (v?.n ?? 0) + 1, last: Date.now() };
  const keys = Object.keys(places.visits);
  if (keys.length > MAX_TRACKED) {
    // Forget the least useful folders.
    keys.sort((a, b) => score(places.visits[a]) - score(places.visits[b]));
    for (const k of keys.slice(0, keys.length - MAX_TRACKED)) delete places.visits[k];
  }
  persist();
}

/** Visits weighted by recency, like zoxide's frecency. */
function score(v: Visit, now = Date.now()): number {
  const age = now - v.last;
  return v.n * (age < 3_600_000 ? 4 : age < 86_400_000 ? 2 : age < 7 * 86_400_000 ? 1 : 0.25);
}

/** Most visited folders that aren't pinned (home and / are too common to be useful). */
export function frequent(limit = 8, home = ""): string[] {
  return Object.entries(places.visits)
    .filter(([d]) => !places.pinned.includes(d) && d !== "/" && d !== home)
    .sort((a, b) => score(b[1]) - score(a[1]))
    .slice(0, limit)
    .map(([d]) => d);
}

export const isPinned = (dir: string) => places.pinned.includes(dir);

export function togglePin(dir: string) {
  places.pinned = isPinned(dir) ? places.pinned.filter((d) => d !== dir) : [...places.pinned, dir];
  persist();
}

/** Apps in menu order: the one used last first. */
export function appsByUse(): FolderApp[] {
  const last = places.apps.find((a) => a.path === places.lastApp);
  return last ? [last, ...places.apps.filter((a) => a !== last)] : places.apps;
}

export async function loadApps() {
  places.apps = await invoke<FolderApp[]>("folder_apps").catch(() => []);
}

/** Resolves to an error message, or "". */
export async function openIn(app: FolderApp, dir: string): Promise<string> {
  try {
    await invoke("open_in_app", { app: app.path, dir });
    places.lastApp = app.path;
    persist();
    return "";
  } catch (e) {
    return `Couldn't open ${dir} in ${app.name}: ${e}`;
  }
}

/** The folder menu (right-click a folder, or the "…" buttons): one at a time, mounted in App. */
export const folderMenu = $state({ dir: null as string | null, x: 0, y: 0 });

export function openFolderMenu(dir: string, e: MouseEvent) {
  e.preventDefault();
  e.stopPropagation();
  const r = (e.currentTarget as HTMLElement | null)?.getBoundingClientRect();
  // From a button: below it; from a right-click: at the pointer.
  const fromButton = e.type === "click" && r;
  Object.assign(folderMenu, { dir, x: fromButton ? r.left : e.clientX, y: fromButton ? r.bottom + 2 : e.clientY });
}

/**
 * Dev-only browser preview (preview.html). Mocks Tauri, then mounts the real App.
 *
 *   ?theme=<id>      a theme id from src/lib/themes.ts (tron, dracula, solarized-light…)
 *   ?file=<path>     open a file tab: "md" / "code" / "image" shortcuts, or a full path
 *   ?approval=1      show the approval popup with a Bash command
 *   ?quit=1          with ?file=: edit the file, then press ⌘Q (shows the unsaved-changes prompt)
 *   ?tab=tasks       start on the TASKS tab (Get It Done tasks)
 *   ?empty=1         terminal and file panel start in an empty folder
 *   ?error=1         Claude usage error (stale numbers) and the network offline
 *   ?ratelimit=1     Claude usage rate limited (stale numbers, next try time)
 */
import { mockIPC, mockWindows } from "@tauri-apps/api/mocks";
import { createBackend } from "./backend";
import { PROJECT } from "./fixtures";

const q = new URLSearchParams(location.search);
const flag = (k: string) => q.has(k) && q.get(k) !== "0";
const backend = createBackend({ empty: flag("empty"), error: flag("error"), approval: flag("approval"), rateLimit: flag("ratelimit"), configError: flag("configerror") });

mockWindows("main");
mockIPC((cmd, args) => backend.handle(cmd, args as Record<string, any>), { shouldMockEvents: true });

// Import the app only after the mocks exist: its modules touch Tauri at load time.
const [{ mount }, { default: App }, state, { THEMES, applyCss }] = await Promise.all([
  import("svelte"),
  import("../App.svelte"),
  import("../lib/state.svelte"),
  import("../lib/themes"),
]);
await import("../app.css");

// Applied without saving, so a ?theme link doesn't stick to later preview loads.
const theme = THEMES.find((t) => t.id === q.get("theme"));
if (theme) { state.ui.theme = theme; applyCss(theme); }

mount(App, { target: document.getElementById("app")! });

// Panels register their listeners in onMount; start events once they're up.
setTimeout(() => backend.startEvents(), 100);

const SHORTCUTS: Record<string, string> = {
  md: `${PROJECT}/README.md`,
  code: `${PROJECT}/src/lib/format.ts`,
  image: `${PROJECT}/logo.svg`,
};
const file = q.get("file");
if (file) state.openFile(SHORTCUTS[file] ?? file);
if (q.get("tab") === "tasks") state.ui.tab = state.TASKS_TAB;

// Stand-in for the core: ⌘Q asks the UI while anything is unsaved, else "quits".
const { emit } = await import("@tauri-apps/api/event");
addEventListener("keydown", (e) => {
  if (!flag("quit") || !e.metaKey || e.key.toLowerCase() !== "q") return;
  e.preventDefault();
  if (state.tabs.dirty.length) emit("quit-requested");
  else backend.handle("quit_app");
}, true);

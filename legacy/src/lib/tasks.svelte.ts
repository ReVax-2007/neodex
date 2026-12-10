import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";

// Get It Done's task list, shared by the TASKS tab and the side panel. The core reads and
// writes its database and emits `tasks-changed` whenever either app writes; this reloads.

export type Priority = "High" | "Medium" | "Low";
export interface Task { id: number; title: string; body: string; priority: Priority; due: string; completed: boolean; tags: string[]; contexts: string[] }
export interface TaskList { exists: boolean; path: string; tasks: Task[]; deleted: number }

export const taskStore = $state({ data: null as TaskList | null, error: "", now: Date.now() });

let loadSeq = 0;
export async function loadTasks() {
  const seq = ++loadSeq;
  try {
    const d = await invoke<TaskList>("tasks_list");
    if (seq !== loadSeq) return; // a newer load finished first
    taskStore.data = d;
    taskStore.error = "";
  } catch (e) {
    if (seq === loadSeq) taskStore.error = String(e);
  }
}

/** Start loading and following changes; call once. */
export function watchTasks(): () => void {
  loadTasks();
  const un = listen("tasks-changed", () => loadTasks());
  const t = setInterval(() => (taskStore.now = Date.now()), 30_000);
  return () => { un.then((f) => f()); clearInterval(t); };
}

/** Run a task command; resolves to an error message, or "" on success. Always reloads. */
export async function taskCall(cmd: string, args: Record<string, unknown>): Promise<string> {
  try { await invoke(cmd, args); return ""; } catch (e) { return String(e); }
  finally { await loadTasks(); }
}

// ── Time and formatting ──
export const dueAt = (t: Task) => Date.parse(t.due);
export const endOfToday = (now: number) => new Date(new Date(now).setHours(23, 59, 59, 999)).getTime();
export const isOverdue = (t: Task, now: number) => !t.completed && dueAt(t) < now;
export const isToday = (t: Task, now: number) => !t.completed && dueAt(t) >= now && dueAt(t) <= endOfToday(now);
/** Due date as the edit fields show it: `YYYY-MM-DD HH:MM`. */
export const editDue = (t: Task) => t.due.slice(0, 16).replace("T", " ");
export const nextPriority = (p: Priority): Priority => (p === "High" ? "Low" : p === "Low" ? "Medium" : "High");

/** Title without #tag / @context words, which are shown as chips instead. */
export const plain = (title: string) => title.split(/\s+/).filter((w) => !/^[#@]\w/.test(w)).join(" ") || title;

export const absolute = (t: Task) =>
  new Date(dueAt(t)).toLocaleString([], { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit" });

function span(ms: number): string {
  const m = Math.round(Math.abs(ms) / 60_000), h = Math.round(m / 60), d = Math.round(h / 24);
  return m < 60 ? `${m}m` : h < 48 ? `${h}h` : `${d}d`;
}

export function relative(t: Task, now: number): string {
  const at = dueAt(t);
  if (Number.isNaN(at)) return t.due;
  const ms = at - now;
  if (t.completed) return absolute(t);
  if (ms < 0) return `${span(ms)} overdue`;
  if (at <= endOfToday(now)) return ms < 3_600_000 ? `in ${span(ms)}` : `today ${new Date(at).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" })}`;
  return ms < 7 * 86_400_000
    ? new Date(at).toLocaleString([], { weekday: "short", hour: "numeric", minute: "2-digit" })
    : new Date(at).toLocaleDateString([], { day: "numeric", month: "short" });
}

export const urgency = (t: Task, now: number) => (isOverdue(t, now) ? "overdue" : !t.completed && dueAt(t) - now < 86_400_000 ? "soon" : "");

/** Open tasks first, then by due date. */
export const byDue = (a: Task, b: Task) => Number(a.completed) - Number(b.completed) || dueAt(a) - dueAt(b) || a.id - b.id;

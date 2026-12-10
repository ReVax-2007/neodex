import { invoke } from "@tauri-apps/api/core";
import { runCommand, sendInput, ui, TERMINAL_TAB } from "./state.svelte";
import { focusedPane, views } from "./terms.svelte";

// The Commands panel: commands you saved, your shell's aliases, and the ones you run most
// (from its history; src-tauri/src/commands.rs).

export interface Alias { name: string; value: string }
export interface Frequent { command: string; count: number }
interface ShellCommands { shell: string; aliases: Alias[]; frequent: Frequent[] }

const SAVED_KEY = "neodex.commands";

function load(): string[] {
  try {
    const v = JSON.parse(localStorage.getItem(SAVED_KEY) ?? "[]");
    return Array.isArray(v) ? v.filter((x) => typeof x === "string") : [];
  } catch { return []; }
}

export const commands = $state<{ saved: string[]; shell: ShellCommands | null; loading: boolean; error: string }>({
  saved: load(), shell: null, loading: false, error: "",
});

const persist = () => { try { localStorage.setItem(SAVED_KEY, JSON.stringify(commands.saved)); } catch { /* ignore */ } };

export function saveCommand(command: string) {
  command = command.trim();
  if (!command || commands.saved.includes(command)) return;
  commands.saved = [...commands.saved, command];
  persist();
}

export function removeCommand(command: string) {
  commands.saved = commands.saved.filter((c) => c !== command);
  persist();
}

/** Aliases and history; asked of the shell once (it loads your rc files, ~1 s), again on refresh. */
export async function loadShellCommands(force = false) {
  if (commands.loading || (commands.shell && !force)) return;
  commands.loading = true;
  try {
    commands.shell = await invoke<ShellCommands>("shell_commands");
    commands.error = "";
  } catch (e) {
    commands.error = String(e);
  } finally {
    commands.loading = false;
  }
}

/** Run at the prompt of the focused pane; with `insert`, only type it there. Resolves to an error message, or "". */
export async function useCommand(command: string, insert = false): Promise<string> {
  ui.tab = TERMINAL_TAB;
  const pane = focusedPane();
  if (!pane) return "No terminal pane to run it in";
  if (insert) sendInput(command);
  else if (!(await runCommand(command))) return "A program is running in this pane; quit it first, or ⌥-click to type the command into it";
  views.get(pane.id)?.focus();
  return "";
}

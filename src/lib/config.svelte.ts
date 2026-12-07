import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { compile, glyphs, lookup, type Binding } from "./keys";
import { DEFAULT_BINDINGS } from "./defaultBindings";
import type { Profile } from "./profiles";

// ~/.config/neodex/config.toml (src-tauri/src/config.rs), reloaded when the file changes.

export interface Config {
  theme?: string | null; fontFamily?: string | null; fontSize?: number | null; hidePanels: string[];
  cursorStyle?: "block" | "bar" | "underline" | null; cursorBlink?: boolean | null; scrollbackLines?: number | null;
  copyOnSelect?: boolean | null; optionAsAlt?: boolean | null; pasteProtection?: boolean | null; toggleHotkey?: string | null;
  notifications?: boolean | null; backgroundOpacity?: number | null; backgroundBlur?: boolean | null; fontLigatures?: boolean | null;
  keybindings?: Record<string, string>; profiles?: Profile[];
}
export interface ConfigState { path: string; exists: boolean; config: Config; error: string | null; bindings: Binding[] }

let compiled = compile(DEFAULT_BINDINGS), compiledFrom: Binding[] = DEFAULT_BINDINGS;
/** What a key press is bound to: an action id, "text:…", or null. */
export function boundAction(e: KeyboardEvent): string | null {
  const list = settings.state?.bindings ?? DEFAULT_BINDINGS;
  if (list !== compiledFrom) { compiled = compile(list); compiledFrom = list; }
  return lookup(e, compiled);
}

/** An action's shortcut as the menu shows it (⇧⌘D), with the user's own taking precedence. */
export function shortcutFor(action: string): string | undefined {
  const keys = (settings.state?.bindings ?? DEFAULT_BINDINGS).filter((b) => b.action === action).at(-1)?.keys;
  return keys ? glyphs(keys) : undefined;
}

export type Panel = "battery" | "processes" | "network" | "commands" | "tasks" | "claude" | "this-mac";

export const settings = $state<{ state: ConfigState | null; hidden: Panel[]; notice: string }>({ state: null, hidden: [], notice: "" });

const HIDDEN_KEY = "neodex.hiddenPanels";
try { settings.hidden = JSON.parse(localStorage.getItem(HIDDEN_KEY) ?? "[]"); } catch { /* fresh */ }

/** Hidden by the config file or from the palette. */
export const isShown = (p: Panel) => !settings.hidden.includes(p) && !settings.state?.config.hidePanels.includes(p);

/** Show or hide a panel for this Mac (the palette's toggle; the config file can hide it too). */
export function togglePanel(p: Panel) {
  settings.hidden = settings.hidden.includes(p) ? settings.hidden.filter((x) => x !== p) : [...settings.hidden, p];
  try { localStorage.setItem(HIDDEN_KEY, JSON.stringify(settings.hidden)); } catch { /* ignore */ }
}

export const PANELS: { id: Panel; label: string }[] = [
  { id: "battery", label: "Battery" }, { id: "processes", label: "Top processes" }, { id: "network", label: "Network" },
  { id: "commands", label: "Commands" }, { id: "tasks", label: "Tasks" }, { id: "claude", label: "Claude usage" }, { id: "this-mac", label: "This Mac" },
];

/** Load the config and follow changes; `apply` runs on load and after every change. */
export function watchConfig(apply: (s: ConfigState) => void): () => void {
  const set = (s: ConfigState) => { settings.state = s; apply(s); };
  invoke<ConfigState>("config_get").then(set).catch(() => {});
  const un = listen<ConfigState>("config-changed", (e) => set(e.payload));
  return () => { un.then((f) => f()); };
}

/** The config file's path, created from the commented template if it's missing. */
export const configPath = () => invoke<string>("config_create");

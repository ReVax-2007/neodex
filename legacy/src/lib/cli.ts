import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
import { closePane, focusPane, focusedPane, leaves, newTab, split, tabOf, tabTitle, terms, views, type Pane } from "./terms.svelte";

// `neodex <command>` from a shell inside neoDEX (see src-tauri/src/cli.rs and bin/neodex).
// Help text lives in bin/neodex, which answers `help` without the app.

class Usage extends Error {}

interface Parsed { flags: Map<string, string | true>; rest: string[] }

/** Flags before the first positional argument (or `--`); `valued` flags take the next word. */
function parse(args: string[], valued: string[]): Parsed {
  const flags = new Map<string, string | true>();
  let i = 0;
  for (; i < args.length; i++) {
    const a = args[i];
    if (a === "--") { i++; break; }
    if (!a.startsWith("-") || a === "-") break;
    if (valued.includes(a)) {
      if (i + 1 >= args.length) throw new Usage(`${a} needs a value`);
      flags.set(a, args[++i]);
    } else flags.set(a, true);
  }
  return { flags, rest: args.slice(i) };
}

function target(p: Parsed, caller: number | null): Pane {
  const t = p.flags.get("-t");
  const id = typeof t === "string" ? Number(t) : caller ?? focusedPane()?.id;
  const pane = id !== undefined ? terms.panes[id] : undefined;
  if (!pane) throw new Error(`no pane ${typeof t === "string" ? t : ""}`.trim() + " (see neodex ls)");
  return pane;
}

/** Wait for a new pane's shell, so the id we print is usable right away. */
async function started(pane: number): Promise<void> {
  for (let i = 0; i < 40 && terms.panes[pane]?.pty === undefined; i++) await new Promise((r) => setTimeout(r, 50));
}

function ls(json: boolean): string {
  const rows = terms.tabs.flatMap((t, ti) =>
    leaves(t.layout).map((id) => {
      const p = terms.panes[id];
      return {
        tab: ti + 1, tabName: tabTitle(t), pane: id, focused: terms.active === t.id && t.focus === id,
        status: p.alert ?? (p.program ? "running" : "idle"), program: p.program, cwd: p.cwd,
      };
    }),
  );
  if (json) return JSON.stringify(rows, null, 2) + "\n";
  const head = ["TAB", "PANE", "STATUS", "PROGRAM", "CWD"];
  const table = [head, ...rows.map((r) => [`${r.tab} ${r.tabName}`, `${r.pane}${r.focused ? "*" : ""}`, r.status, r.program ?? "-", r.cwd])];
  const w = head.map((_, c) => Math.max(...table.map((r) => r[c].length)));
  return table.map((r) => r.map((v, c) => (c === r.length - 1 ? v : v.padEnd(w[c]))).join("  ")).join("\n") + "\n";
}

function capture(pane: Pane, lines: number | null): string {
  const v = views.get(pane.id);
  if (!v) throw new Error(`pane ${pane.id} isn't ready`);
  const buf = v.term.buffer.active;
  const out: string[] = [];
  const from = lines === null ? buf.viewportY : 0;
  const to = lines === null ? buf.viewportY + v.term.rows : buf.length;
  for (let y = from; y < to; y++) out.push(buf.getLine(y)?.translateToString(true) ?? "");
  while (out.length && !out[out.length - 1]) out.pop();
  return (lines === null ? out : out.slice(-lines)).join("\n") + "\n";
}

async function run(argv: string[], caller: number | null): Promise<string> {
  const [cmd, ...args] = argv;
  switch (cmd) {
    case undefined:
      throw new Usage("no command");
    case "ls":
      return ls(parse(args, []).flags.has("--json"));
    case "split": {
      const p = parse(args, ["-d", "-t"]);
      const d = p.flags.get("-d") ?? "right";
      if (d !== "right" && d !== "down") throw new Usage("-d is right or down");
      const id = split(target(p, caller).id, d === "right" ? "row" : "col", p.rest.join(" ") || null, false);
      if (id === null) throw new Error("couldn't split that pane");
      await started(id);
      return `${id}\n`;
    }
    case "new-tab": {
      const p = parse(args, ["-c"]);
      const dir = p.flags.get("-c");
      const id = newTab(typeof dir === "string" ? dir : (caller !== null ? terms.panes[caller]?.cwd : null) || null, p.rest.join(" ") || null);
      await started(id);
      return `${id}\n`;
    }
    case "send": {
      const p = parse(args, ["-t"]);
      if (!p.rest.length) throw new Usage("send needs text");
      const pane = target(p, caller);
      if (pane.pty === undefined) throw new Error(`pane ${pane.id} has no shell yet`);
      await invoke("pty_write", { id: pane.pty, data: p.rest.join(" ") + (p.flags.has("--no-enter") ? "" : "\r") });
      return "";
    }
    case "capture": {
      const p = parse(args, ["-t", "-n"]);
      const n = p.flags.get("-n");
      if (n !== undefined && !(Number(n) > 0)) throw new Usage("-n is a positive number of lines");
      return capture(target(p, caller), n === undefined ? null : Number(n));
    }
    case "focus": {
      const p = parse(args, ["-t"]);
      if (!p.flags.has("-t")) throw new Usage("focus needs -t PANE");
      focusPane(target(p, caller).id);
      return "";
    }
    case "close": {
      closePane(target(parse(args, ["-t"]), caller).id);
      return "";
    }
    case "notify": {
      const p = parse(args, ["-t"]);
      const pane = target(p, caller);
      pane.alert = "attention";
      pane.note = p.rest.join(" ") || "Needs attention";
      if (!document.hasFocus()) await getCurrentWindow().requestUserAttention(UserAttentionType.Informational).catch(() => {});
      return "";
    }
    case "rename": {
      const p = parse(args, ["-t"]);
      const tab = tabOf(target(p, caller).id);
      if (tab) tab.name = p.rest.join(" ");
      return "";
    }
    default:
      throw new Usage(`unknown command: ${cmd}`);
  }
}

const COMMANDS = ["ls", "split", "new-tab", "send", "capture", "focus", "close", "notify", "rename"];
const cmdHelp = (cmd?: string) => (cmd && COMMANDS.includes(cmd) ? ` ${cmd}` : "");

/** Answer CLI requests from the core; call once. */
export function serveCli(): () => void {
  const un = listen<{ id: number; argv: string[]; pane: number | null }>("cli-request", async ({ payload: r }) => {
    let ok = true, output: string;
    try {
      output = await run(r.argv, r.pane);
    } catch (e) {
      ok = false;
      output = `neodex: ${e instanceof Error ? e.message : e}\n` + (e instanceof Usage ? `Run 'neodex help${cmdHelp(r.argv[0])}' for usage.\n` : "");
    }
    invoke("cli_respond", { id: r.id, ok, output }).catch(() => {});
  });
  return () => { un.then((f) => f()); };
}

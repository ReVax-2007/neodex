/**
 * Mocked Tauri backend for the browser preview: every command the UI invokes, the
 * periodic `stats` / `net` / `claude-usage` events, and a tiny fake zsh behind the PTY.
 * Values are plausible for a 10-core Apple M5 with 16 GiB on a Team plan.
 */
import type { Channel } from "@tauri-apps/api/core";
import { emit } from "@tauri-apps/api/event";
import type { ClaudeUsage, NetSnapshot, Snapshot, SystemInfo } from "../lib/stats";
import { EMPTY_DIR, HOME, PROJECT, TEXT_FILES, entriesOf } from "./fixtures";

export interface PreviewOptions { empty: boolean; error: boolean; approval: boolean; rateLimit?: boolean; configError?: boolean }

const GIB = 1024 ** 3;
const enc = new TextEncoder();
const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));
/** Random walk: drifts slowly toward `target` with a little noise. */
const walk = (v: number, target: number, noise: number, lo: number, hi: number) =>
  clamp(v + (target - v) * 0.08 + (Math.random() - 0.5) * noise, lo, hi);

export function createBackend(opts: PreviewOptions) {
  let cwd = opts.empty ? EMPTY_DIR : PROJECT;
  const files: Record<string, string> = { ...TEXT_FILES };

  // ── Approval requests ──
  const pending = opts.approval
    ? [{
        id: 0, agent: "Claude Code", tool: "Bash", cwd: PROJECT,
        input: {
          command: "git push --force-with-lease origin feature/approval-popup && gh pr create --fill --draft",
          description: "Push the branch and open a draft pull request",
        },
      }]
    : [];

  // ── Fake shells, one per pane ──
  // Besides cd / ls / pwd / clear: `sleep N` runs a "program" for N seconds (tab badge),
  // `bell` rings the bell, `notify text` sends an OSC 9 notification like Claude Code can,
  // `echo`, `seq N` print, `false` fails (red prompt mark).
  interface Shell { ch: Channel<ArrayBuffer | number[]>; cwd: string; line: string; program: string | null }
  const shells = new Map<number, Shell>();
  let nextPty = 1;
  const short = (p: string) => (p === HOME ? "~" : p.split("/").pop() || "/");

  function makeShell(ch: Channel<ArrayBuffer | number[]>, startCwd: string | null, first: boolean) {
    const sh: Shell = { ch, cwd: startCwd ?? cwd, line: "", program: null };
    const out = (s: string) => sh.ch.onmessage(enc.encode(s).buffer as ArrayBuffer);
    // Like neoDEX's zsh integration: OSC 133;D;<status> after a command, OSC 7 cwd, 133;A prompt.
    let status: number | null = null;
    const prompt = () => {
      const done = status === null ? "" : `\x1b]133;D;${status}\x07`;
      status = null;
      out(`${done}\x1b]7;file://m5${encodeURI(sh.cwd)}\x07\x1b]133;A\x07\x1b[1;36mneo@m5\x1b[0m \x1b[1m${short(sh.cwd)}\x1b[0m %\x1b[0m `);
    };
    const ls = () => {
      const names = entriesOf(sh.cwd).filter((e) => !e.hidden).map((e) => (e.isDir ? `\x1b[1;34m${e.name}\x1b[0m` : e.name));
      if (names.length) out(names.join("  ") + "\r\n");
    };
    const run = (cmd: string): boolean => {
      const [name, ...rest] = cmd.trim().split(/\s+/);
      if (!name) return true;
      out("\x1b]133;C\x07");
      status = 0;
      if (name === "echo") out(rest.join(" ") + "\r\n"); // try `echo https://example.com` for links
      else if (name === "false") status = 1;
      else if (name === "seq") for (let i = 1; i <= (Number(rest[0]) || 10); i++) out(`${i}\r\n`);
      else if (name === "cd") {
        const arg = rest.filter((a) => a !== "--").join(" ").replace(/^'(.*)'$/, "$1") || HOME;
        const target = arg === ".." ? sh.cwd.replace(/\/[^/]+$/, "") || "/" : arg.startsWith("/") ? arg : `${sh.cwd}/${arg}`;
        sh.cwd = target.replace(/^~/, HOME);
        if (first) cwd = sh.cwd;
      } else if (name === "ls") ls();
      else if (name === "pwd") out(sh.cwd + "\r\n");
      else if (name === "clear") out("\x1b[H\x1b[2J");
      else if (name === "bell") out("\x07");
      else if (name === "title") out(`\x1b]2;${rest.join(" ")}\x07`);
      else if (name === "link") out(`\x1b]8;;https://example.com\x07example link\x1b]8;;\x07\r\n`);
      else if (name === "notify") out(`\x1b]9;${rest.join(" ") || "Claude needs your input"}\x07`);
      else if (name === "sleep") {
        sh.program = "sleep";
        setTimeout(() => { sh.program = null; out("\r\n"); prompt(); }, (Number(rest[0]) || 3) * 1000);
        return false;
      } else if (name === "exit") out("\r\n[preview: the shell can't exit here]\r\n");
      else { out(`zsh: command not found: ${name}\r\n`); status = 127; }
      return true;
    };
    const type = (data: string) => {
      if (sh.program) return;
      for (const ch of data) {
        if (ch === "\r") { out("\r\n"); const done = run(sh.line); sh.line = ""; if (done) prompt(); }
        else if (ch === "\x15") { out("\b \b".repeat(sh.line.length)); sh.line = ""; } // ^U
        else if (ch === "\x7f") { if (sh.line) { sh.line = sh.line.slice(0, -1); out("\b \b"); } }
        else if (ch >= " ") { sh.line += ch; out(ch); }
      }
    };
    setTimeout(() => {
      if (first) {
        out("Last login: Thu Nov 26 09:12:44 on ttys004\r\n");
        prompt(); out("git status -sb\r\n");
        out("## \x1b[32mfeature/approval-popup\x1b[0m...\x1b[31morigin/feature/approval-popup\x1b[0m [ahead 2]\r\n");
        out(" \x1b[31mM\x1b[0m src/lib/ApprovalPopup.svelte\r\n \x1b[31mM\x1b[0m src-tauri/src/approvals.rs\r\n");
        prompt(); out("ls\r\n");
        ls();
      }
      prompt();
    }, 50);
    return { sh, type };
  }
  const typers = new Map<number, (d: string) => void>();

  // ── Periodic events ──
  const cores = [38, 31, 27, 22, 9, 6, 5, 4, 3, 3];
  const targets = [...cores];
  let mem = 11.2 * GIB, swap = 1.3 * GIB, uptime = 3 * 86400 + 4 * 3600 + 17 * 60;
  const procs = [
    { pid: 812, name: "WindowServer", cpu: 14, memPct: 1.9 },
    { pid: 40211, name: "neodex", cpu: 9, memPct: 1.1 },
    { pid: 39877, name: "claude", cpu: 7, memPct: 2.6 },
    { pid: 1290, name: "Safari", cpu: 5, memPct: 4.8 },
    { pid: 40230, name: "node", cpu: 4, memPct: 1.4 },
    { pid: 377, name: "mds_stores", cpu: 2, memPct: 0.6 },
    { pid: 40102, name: "rust-analyzer", cpu: 2, memPct: 3.1 },
    { pid: 520, name: "kernel_task", cpu: 1, memPct: 0.3 },
    // Quieter processes: only reachable through the filter (or the memory sort).
    { pid: 1301, name: "Safari Networking", cpu: 0.4, memPct: 0.5 },
    { pid: 1302, name: "com.apple.WebKit.WebContent", cpu: 0.8, memPct: 6.2 },
    { pid: 1303, name: "com.apple.WebKit.GPU", cpu: 0.6, memPct: 1.2 },
    { pid: 640, name: "Finder", cpu: 0.2, memPct: 0.9 },
    { pid: 702, name: "Dock", cpu: 0.1, memPct: 0.4 },
    { pid: 41010, name: "Slack", cpu: 0.9, memPct: 5.1 },
    { pid: 41011, name: "Slack Helper (Renderer)", cpu: 0.5, memPct: 3.4 },
    { pid: 42001, name: "zsh", cpu: 0, memPct: 0.1 },
    { pid: 42002, name: "zsh", cpu: 0, memPct: 0.1 },
    { pid: 42100, name: "sleep", cpu: 0, memPct: 0 },
  ];
  /** Owner of each fake process: system ones aren't yours, so quitting them fails like it would. */
  const ROOT_PIDS = new Set([812, 377, 520]);
  const SELF_PID = 40211;
  const withMem = (p: (typeof procs)[number]) => ({ ...p, mem: (p.memPct / 100) * 16 * GIB });

  function stats(): Snapshot {
    if (Math.random() < 0.1) targets.forEach((_, i) => (targets[i] = (i < 4 ? 15 : 2) + Math.random() * (i < 4 ? 45 : 12)));
    cores.forEach((v, i) => (cores[i] = walk(v, targets[i], 6, 0, 100)));
    mem = walk(mem, 11.5 * GIB, 0.08 * GIB, 8 * GIB, 15.5 * GIB);
    swap = walk(swap, 1.3 * GIB, 0.01 * GIB, 0, 4 * GIB);
    uptime += 2;
    procs.forEach((p) => (p.cpu = walk(p.cpu, p.cpu, 3, 0, 120)));
    const top = [...procs].sort((a, b) => b.cpu - a.cpu).slice(0, 8).map(withMem);
    const topMem = [...procs].sort((a, b) => b.memPct - a.memPct).slice(0, 8).map(withMem);
    return {
      cpuFreqMin: 0, cpuFreqMax: 0, tempC: 41 + cores[0] / 8, power: {
        battery: opts.error ? null : {
          percent: 82, state: "battery", minutes: 312, healthPct: 98.2, capacityMah: 6139, designMah: 6249,
          cycles: 34, tempC: 30.3, watts: -9.6, adapterWatts: null,
        },
        lowPowerMode: false,
        devices: [{ name: "Magic Mouse", percent: 57 }, { name: "Magic Keyboard", percent: 14 }],
      },
      cpuTotal: cores.reduce((a, b) => a + b, 0) / cores.length, cpuCores: [...cores],
      memUsed: mem, memTotal: 16 * GIB, swapUsed: swap, swapTotal: 3 * GIB,
      load: [3.1, 2.8, 2.6], uptime, processCount: 612, top, topMem,
    };
  }

  let rx = 180_000, tx = 40_000, rxTotal = 18.4 * GIB, txTotal = 2.9 * GIB, ping = 14;
  function net(): NetSnapshot {
    if (opts.error) {
      return { online: false, interface: "en0", ipv4: "192.168.1.42", pingMs: null, rxPerSec: 0, txPerSec: 0,
        rxTotal, txTotal, publicIp: null, dns: ["192.168.1.1"] };
    }
    rx = walk(rx, Math.random() < 0.15 ? 2_400_000 : 150_000, 120_000, 2_000, 12_000_000);
    tx = walk(tx, Math.random() < 0.1 ? 600_000 : 35_000, 30_000, 1_000, 3_000_000);
    rxTotal += rx * 2; txTotal += tx * 2;
    ping = walk(ping, 14, 3, 8, 60);
    return { online: true, interface: "en0", ipv4: "192.168.1.42", pingMs: ping, rxPerSec: rx, txPerSec: tx,
      rxTotal, txTotal, publicIp: "203.0.113.24", dns: ["192.168.1.1", "1.1.1.1"] };
  }

  const inHours = (h: number) => new Date(Date.now() + h * 3_600_000).toISOString();
  let session = 37;
  // ?ratelimit=1: the last good numbers are 9 minutes old and the next try is in 8.
  const limitedSince = Date.now() - 9 * 60_000, retryAt = Date.now() + 8 * 60_000;
  function usage(): ClaudeUsage {
    if (opts.rateLimit) {
      return { plan: "team", limits: [
        { key: "five_hour", label: "Current session (5h)", percent: 64, resetsAt: inHours(2.6) },
        { key: "seven_day", label: "Week · all models", percent: 78, resetsAt: inHours(3 * 24 + 5) },
      ], extra: null, updatedAt: limitedSince, error: "Rate limited by Anthropic", retryAt };
    }
    session = clamp(session + Math.random() * 1.5, 0, 100);
    return {
      plan: "team",
      limits: [
        { key: "five_hour", label: "Current session (5h)", percent: session, resetsAt: inHours(2.6) },
        { key: "seven_day", label: "Week · all models", percent: 78, resetsAt: inHours(3 * 24 + 5) },
        { key: "seven_day_sonnet", label: "Week · Sonnet", percent: 93, resetsAt: inHours(3 * 24 + 5) },
      ],
      extra: { enabled: false, usedCredits: null, monthlyLimit: null, percent: null },
      updatedAt: opts.error ? Date.now() - 14 * 60_000 : Date.now(),
      error: opts.error ? "Network error: io: failed to lookup address information: nodename nor servname provided" : null,
      retryAt: null,
    };
  }

  function startEvents() {
    const tick = () => { emit("stats", stats()); emit("net", net()); };
    tick();
    setInterval(tick, 2000);
    emit("claude-usage", usage());
    setInterval(() => emit("claude-usage", usage()), 60_000);
  }

  // ── Tasks (Get It Done's database) ──
  const iso = (d: Date) => new Date(d.getTime() - d.getTimezoneOffset() * 60_000).toISOString().slice(0, 19);
  const day = (offset: number, h: number, m = 0) => { const d = new Date(); d.setDate(d.getDate() + offset); d.setHours(h, m, 0, 0); return iso(d); };
  const words = (mark: string, ...texts: string[]) =>
    [...new Set(texts.join(" ").match(new RegExp(`\\${mark}[\\w-]+`, "g"))?.map((w) => w.slice(1).toLowerCase()) ?? [])];
  let nextId = 1;
  const task = (title: string, body: string, priority: string, due: string, completed = false) =>
    ({ id: nextId++, title, body, priority, due, completed, tags: words("#", title, body), contexts: words("@", title, body) });
  const tasks = opts.empty ? [] : [
    task("Renew TLS certificate on the NAS #homelab @desk", "Expires Friday. Use the DNS challenge.\n- [ ] export old cert\n- [ ] restart caddy", "High", day(-1, 17)),
    task("Review approval-popup PR #neodex @mac", "Check the hang-up detection on 47821.", "High", day(0, 15, 30)),
    task("Call the dentist @phone", "", "Medium", day(0, 17)),
    task("Write release notes #neodex", "", "Medium", day(1, 9)),
    task("Buy wheat berries #home @errands", "", "Low", day(3, 9)),
    task("Plan Windows port #neodex", "ConPTY via portable-pty; test WebView2.", "Low", day(12, 17)),
    task("Back up dotfiles #homelab", "", "Medium", day(-2, 9), true),
  ];
  const bin: typeof tasks = [];
  function due(s: string) {
    const t = s.trim().toLowerCase();
    if (!t || t === "eod") return day(0, 17);
    if (t === "tomorrow") return day(1, 9);
    if (/^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/.test(t)) return t.replace(" ", "T") + ":00";
    throw `"${s.trim()}" isn't a due date. Use eod, eow, eom, a weekday, tomorrow, or YYYY-MM-DD HH:MM`;
  }
  function find(id: number) {
    const t = tasks.find((t) => t.id === id);
    if (!t) throw "That task no longer exists. It may have been deleted in Get It Done";
    return t;
  }

  // ── Commands ──
  function handle(cmd: string, args: Record<string, any> = {}): unknown {
    switch (cmd) {
      case "pty_spawn": {
        const id = nextPty++;
        const { sh, type } = makeShell(args.onData, args.cwd, id === 1);
        shells.set(id, sh);
        typers.set(id, type);
        return id;
      }
      case "pty_write": typers.get(args.id)?.(args.data); return null;
      case "pty_pause": case "pty_detach": return null;
      // A tab moved to another window: its shell now prints there.
      case "pty_attach": { const sh = shells.get(args.id); if (!sh) throw "no such session"; sh.ch = args.onData; return null; }
      // The preview has one window: keep what a new one would open with, for checking.
      case "window_new": (window as any).__previewWindows = [...((window as any).__previewWindows ?? []), args]; console.info("[preview] new window", args); return null;
      case "window_adopt": case "window_close": return null;
      case "window_close_if_others": return false;
      case "opens_take": return [];
      case "secure_input_toggle": return true;
      case "make_default_terminal": return "neoDEX now opens shell scripts and ssh:// links.";
      case "tmux_sessions": return [{ name: "work", windows: 3, attached: false }, { name: "notes", windows: 1, attached: true }];
      case "pty_kill": shells.delete(args.id); typers.delete(args.id); return null;
      case "pty_resize": case "set_unsaved": case "cli_respond": return null;
      case "pty_cwd": return shells.get(args.id)?.cwd ?? null;
      case "pty_state": { const sh = shells.get(args.id); return sh ? { cwd: sh.cwd, program: sh.program } : null; }
      case "get_start_dir": return cwd;
      case "quit_request": console.info("[preview] quit requested"); return null;
      case "plugin:window|request_user_attention": return null;
      case "pty_busy": return !!shells.get(args.id)?.program;
      case "list_dir": {
        const path: string = args.path;
        return {
          path, parent: path === "/" ? null : path.replace(/\/[^/]+$/, "") || "/",
          entries: entriesOf(path), mount: "/", mountUsedPct: 61.4,
        };
      }
      case "read_text_file": {
        const text = files[args.path];
        if (text === undefined) throw "No such file or directory (os error 2)";
        return { text, size: text.length, tooLarge: false };
      }
      case "write_text_file": files[args.path] = args.text; return null;
      case "read_binary_file": {
        const text = files[args.path];
        if (text === undefined) throw "No such file or directory (os error 2)";
        return enc.encode(text).buffer;
      }
      case "open_path": console.info("[preview] open externally:", args.path); return null;
      case "path_kinds": return (args.paths as string[]).map((p) => {
        if (files[p] !== undefined) return "file";
        const slash = p.lastIndexOf("/");
        const e = entriesOf(p.slice(0, slash) || "/").find((x) => x.name === p.slice(slash + 1));
        return e ? (e.isDir ? "dir" : "file") : null;
      });
      case "notify": console.info("[preview] notification:", args.title, args.body); return null;
      case "config_get":
        return { path: "/Users/neo/.config/neodex/config.toml", exists: !!opts.configError, config: { hidePanels: [] },
          error: opts.configError ? "unknown field `colour`, expected one of `theme`, `font-family`, `font-size`, `hide-panels`" : null };
      case "config_create": return "/Users/neo/.config/neodex/config.toml";
      case "shell_commands": return {
        shell: "zsh",
        aliases: [{ name: "gst", value: "git status" }, { name: "gco", value: "git checkout" }, { name: "ll", value: "lsd -l" }, { name: "la", value: "lsd -la" }, { name: "dev", value: "npm run dev" }],
        frequent: [{ command: "git status", count: 212 }, { command: "npm run tauri dev", count: 88 }, { command: "cargo test --lib", count: 41 }, { command: "ls", count: 39 }, { command: "claude", count: 25 }],
      };
      case "theme_files": return [{ source: "ghostty", name: "Kanagawa Wave" }, { source: "ghostty", name: "Everforest Dark Hard" }, { source: "file", name: "Broken.conf" }];
      case "theme_file":
        if (args.name === "Broken.conf") throw new Error("not a theme");
        return "background = #1f1f28\nforeground = #dcd7ba\n" + ["#090618","#c34043","#76946a","#c0a36e","#7e9cd8","#957fb8","#6a9589","#c8c093","#727169","#e82424","#98bb6c","#e6c384","#7fb4ca","#938aa9","#7aa89f","#dcd7ba"].map((c, i) => `palette = ${i}=${c}`).join("\n");
      case "about":
        return { user: "xvoet", host: "Xaviers-MacBook-Pro", os: "macOS 26.5.1 Tahoe (25F80)", kernel: "Darwin 25.5.0",
          model: "MacBook Pro (Mac17,2)", chip: "Apple M5 · 10 cores (4 Super, 6 Efficiency)", gpu: "Apple M5 · 10 cores · Metal 4",
          memory: "16 GB", displays: ["Color LCD 3024×1964 Retina"], shell: "zsh 5.9", packages: "135 (brew), 5 (cask), 1 (cargo)", version: "0.1.0" };
      case "system_info":
        return {
          os: "Darwin", osVersion: "26.1", hostname: "m5", manufacturer: "Apple", model: "Mac17,2",
          chassis: "Laptop", cpuBrand: "Apple M5", cores: 10, perfCores: 4, effCores: 6,
        } satisfies SystemInfo;
      case "claude_usage": return usage();
      case "find_processes": {
        const q = String(args.query ?? "").trim().toLowerCase();
        const key = args.sort === "mem" ? "memPct" : "cpu";
        return procs.filter((p) => p.name.toLowerCase().includes(q)).sort((a, b) => b[key] - a[key]).slice(0, 30)
          .map((p) => ({ ...withMem(p), user: ROOT_PIDS.has(p.pid) ? "root" : "neo" }));
      }
      case "kill_process": {
        const pid = Number(args.pid);
        if (pid <= 1) throw "neoDEX won't signal the system's launchd or kernel";
        if (pid === SELF_PID) throw "That's neoDEX itself; quit it from its menu instead";
        if (ROOT_PIDS.has(pid)) throw "That process belongs to another user";
        const i = procs.findIndex((p) => p.pid === pid);
        if (i < 0) throw "That process has already exited";
        console.info(`[preview] ${args.force ? "SIGKILL" : "SIGTERM"} ${pid} (${procs[i].name})`);
        procs.splice(i, 1);
        return null;
      }
      case "approval_pending": return pending.slice();
      case "approval_respond": {
        const i = pending.findIndex((r) => r.id === args.id);
        if (i < 0) throw "request already closed";
        pending.splice(i, 1);
        console.info(`[preview] approval ${args.id}: ${args.allow ? "allow" : "deny"}`);
        setTimeout(() => emit("approval-closed", args.id));
        return null;
      }
      case "tasks_list":
        return { exists: !opts.empty, path: `${HOME}/Library/Application Support/com.bushidodojosoftware.get_it_done/tasks.db`, tasks: structuredClone(tasks), deleted: bin.length };
      case "task_add": {
        if (!args.title.trim()) throw "A task needs a title";
        tasks.push(task(args.title.trim(), args.body, args.priority, due(args.due)));
        return null;
      }
      case "task_update": {
        const t = find(args.id);
        Object.assign(t, { title: args.title.trim(), body: args.body, priority: args.priority, due: due(args.due),
          tags: words("#", args.title, args.body), contexts: words("@", args.title, args.body) });
        return null;
      }
      case "task_set_completed": find(args.id).completed = args.completed; return null;
      case "task_delete": bin.push(...tasks.splice(tasks.indexOf(find(args.id)), 1)); return null;
      case "task_undo_delete": { const t = bin.pop(); if (t) tasks.push(t); return t?.id ?? null; }
      case "folder_apps":
        return [
          { name: "Finder", path: "/System/Library/CoreServices/Finder.app" },
          { name: "VS Code", path: "/Applications/Visual Studio Code.app" },
          { name: "IntelliJ IDEA", path: "/Applications/IntelliJ IDEA.app" },
          { name: "Ghostty", path: "/Applications/Ghostty.app" },
        ];
      case "open_in_app": console.info(`[preview] open ${args.dir} in ${args.app}`); return null;
      case "quit_app": emit("before-quit"); console.info("[preview] quit"); document.title = "quit"; return null;
      case "plugin:window|is_fullscreen": return true;
      case "plugin:window|set_fullscreen": case "plugin:window|start_dragging": return null;
    }
    console.warn("[preview] unmocked command:", cmd, args);
    throw `unmocked command: ${cmd}`;
  }

  return { handle, startEvents };
}

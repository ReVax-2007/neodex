<script lang="ts">
  import { onMount } from "svelte";
  import { Terminal } from "@xterm/xterm";
  import { FitAddon } from "@xterm/addon-fit";
  import { WebglAddon } from "@xterm/addon-webgl";
  import { Channel, invoke } from "@tauri-apps/api/core";
  import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
  import { listen } from "@tauri-apps/api/event";
  import { terminalTheme } from "./themes";
  import { session, ui } from "./state.svelte";
  import { activeTab, clearSeen, closePane, focusPane, isVisible, isWatched, noteDir, terms, views } from "./terms.svelte";
  import "@xterm/xterm/css/xterm.css";

  // One pane: an xterm and its shell. Also tracks what the pane is doing for the tab badges:
  // a running program, a command that finished while you weren't looking, a bell or an
  // agent notification (OSC 9 / 99 / 777, which Claude Code and others can send).

  let { paneId }: { paneId: number } = $props();

  const POLL_MS = 1500;
  /** Commands shorter than this don't earn a "finished" badge. */
  const NOTEWORTHY_MS = 5_000;
  /** ...and longer ones bounce the Dock icon when neoDEX isn't focused. */
  const BOUNCE_MS = 30_000;

  let host: HTMLDivElement;
  let term: Terminal | undefined;
  let ready = $state(false);
  const pane = $derived(terms.panes[paneId]);

  $effect(() => {
    const t = terminalTheme(ui.theme);
    if (term) term.options.theme = t;
  });

  // Take keyboard focus when this becomes the focused pane of the visible tab.
  $effect(() => {
    if (ready && term && isVisible(paneId) && activeTab()?.focus === paneId) {
      term.focus();
      clearSeen(paneId);
    }
  });

  function bounce() {
    if (!document.hasFocus()) getCurrentWindow().requestUserAttention(UserAttentionType.Informational).catch(() => {});
  }

  function alert(kind: "done" | "attention", note: string) {
    const p = terms.panes[paneId];
    if (!p || isWatched(paneId)) return;
    if (p.alert !== "attention") p.alert = kind; // attention outranks done
    p.note = note;
    if (kind === "attention") bounce();
  }

  onMount(() => {
    const t = (term = new Terminal({
      fontFamily: '"SF Mono", "JetBrains Mono", Menlo, monospace',
      fontSize: 13,
      lineHeight: 1.1,
      cursorBlink: true,
      scrollback: 10_000,
      macOptionIsMeta: true,
      allowProposedApi: true,
      theme: terminalTheme(ui.theme),
    }));
    const fit = new FitAddon();
    t.loadAddon(fit);
    t.open(host);
    try {
      const gl = new WebglAddon();
      gl.onContextLoss(() => gl.dispose()); // falls back to the DOM renderer
      t.loadAddon(gl);
    } catch {
      /* WebGL unavailable (or too many contexts): DOM renderer */
    }
    fit.fit();
    views.set(paneId, { term: t, focus: () => t.focus() });
    ready = true;

    let id: number | undefined;
    let alive = true;

    const poll = async () => {
      const p = terms.panes[paneId];
      if (id === undefined || !p) return;
      const s = await invoke<{ cwd: string | null; program: string | null } | null>("pty_state", { id }).catch(() => null);
      if (!s || !alive) return;
      if (s.cwd && s.cwd !== p.cwd) { p.cwd = s.cwd; noteDir(s.cwd); }
      if (s.program && !p.program) p.startedAt = Date.now();
      if (!s.program && p.program) {
        const took = Date.now() - p.startedAt;
        if (took >= NOTEWORTHY_MS) {
          alert("done", `${p.program} finished after ${Math.round(took / 1000)}s`);
          if (took >= BOUNCE_MS) bounce();
        }
      }
      p.program = s.program;
    };

    const onData = new Channel<ArrayBuffer | number[]>();
    let ran = false;
    onData.onmessage = (chunk) => {
      t.write(new Uint8Array(chunk));
      const p = terms.panes[paneId];
      if (!p) return;
      if (!isVisible(paneId)) p.unread = true;
      // A command to run in this pane: type it once the shell has printed its first prompt.
      if (p.run && !ran) {
        ran = true;
        const cmd = p.run;
        setTimeout(() => id !== undefined && invoke("pty_write", { id, data: cmd + "\r" }).catch(() => {}), 250);
        p.run = null;
      }
    };
    const { cols, rows } = t;
    invoke<number>("pty_spawn", { cols, rows, cwd: pane?.startCwd ?? null, pane: paneId, onData })
      .then((sid) => {
        if (!alive) return void invoke("pty_kill", { id: sid }).catch(() => {});
        id = sid;
        const p = terms.panes[paneId];
        if (p) p.pty = sid;
        poll();
        if (t.cols !== cols || t.rows !== rows) invoke("pty_resize", { id, cols: t.cols, rows: t.rows }).catch(() => {});
      })
      .catch((e) => t.write(`\r\n\x1b[31mfailed to start shell: ${e}\x1b[0m\r\n`));

    // The shell exited (`exit`, Ctrl-D): close the pane. The core quits neoDEX when the last
    // shell exits, unless files are unsaved (closePane then opens a fresh tab).
    const unExit = listen<number>("pty-exit", (e) => {
      if (e.payload !== id) return;
      id = undefined;
      closePane(paneId);
    });

    t.onData((data) => {
      if (id === undefined) return;
      invoke("pty_write", { id, data }).catch(() => {});
      // After Enter, pick up `cd` quickly and refresh the file panel once the command has run.
      if (data.includes("\r")) {
        setTimeout(poll, 200);
        setTimeout(() => session.tick++, 700);
      }
    });
    t.onResize(({ cols, rows }) => id !== undefined && invoke("pty_resize", { id, cols, rows }).catch(() => {}));
    t.onBell(() => alert("attention", "Bell"));
    // Desktop notifications from programs: OSC 9 (iTerm2), OSC 777 notify (Ghostty, urxvt), OSC 99 (kitty).
    t.parser.registerOscHandler(9, (d) => {
      if (/^4;/.test(d)) return true; // OSC 9;4 is a progress report, not a notification
      alert("attention", d);
      return true;
    });
    t.parser.registerOscHandler(777, (d) => {
      const [kind, title, body] = d.split(";");
      if (kind === "notify") alert("attention", [title, body].filter(Boolean).join(": "));
      return true;
    });
    t.parser.registerOscHandler(99, (d) => {
      const text = d.slice(d.indexOf(";") + 1);
      if (text) alert("attention", text);
      return true;
    });
    t.textarea?.addEventListener("focus", () => {
      if (activeTab()?.focus !== paneId || !isVisible(paneId)) focusPane(paneId);
      else clearSeen(paneId);
    });

    const timer = setInterval(() => poll(), POLL_MS);
    const ro = new ResizeObserver(() => { if (host.clientWidth && host.clientHeight) fit.fit(); });
    ro.observe(host);

    return () => {
      alive = false;
      clearInterval(timer);
      unExit.then((f) => f());
      ro.disconnect();
      views.delete(paneId);
      if (id !== undefined) invoke("pty_kill", { id }).catch(() => {});
      if (session.id === id) session.id = undefined;
      t.dispose();
      term = undefined;
    };
  });
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="wrap" onmousedown={() => focusPane(paneId)}>
  <div class="term" bind:this={host}></div>
</div>

<style>
  /* Padding goes here, not on .term: the fit addon sizes rows and columns from .term's
     height and width, which with border-box would include the padding and clip the last row. */
  .wrap { position: relative; width: 100%; height: 100%; min-height: 0; padding: 6px 8px; }
  .term { width: 100%; height: 100%; }
</style>

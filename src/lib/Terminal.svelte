<script lang="ts">
  import { onMount, tick } from "svelte";
  import { Terminal, type IMarker } from "@xterm/xterm";
  import { FitAddon } from "@xterm/addon-fit";
  import { WebglAddon } from "@xterm/addon-webgl";
  import { SearchAddon, type ISearchOptions } from "@xterm/addon-search";
  import { WebLinksAddon } from "@xterm/addon-web-links";
  import { SerializeAddon } from "@xterm/addon-serialize";
  import { Channel, invoke } from "@tauri-apps/api/core";
  import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
  import { listen } from "@tauri-apps/api/event";
  import { terminalTheme } from "./themes";
  import { session, ui } from "./state.svelte";
  import {
    activeTab, clearSeen, closePane, focusPane, isVisible, isWatched, noteDir, noteOutput, takeRestored, termFont, terms, views,
  } from "./terms.svelte";
  import Icon from "./Icon.svelte";
  import "@xterm/xterm/css/xterm.css";

  // One pane: an xterm and its shell. Also tracks what the pane is doing for the tab badges:
  // a running program, a command that finished while you weren't looking, a bell or an
  // agent notification (OSC 9 / 99 / 777, which Claude Code and others can send).
  //
  // With neoDEX's zsh integration (src-tauri/shell-integration) the shell also reports its
  // folder (OSC 7) and its prompts and commands (OSC 133), which drive the badges directly;
  // polling the core for the foreground program is then only a slow fallback.

  let { paneId }: { paneId: number } = $props();

  /** Polling the core for cwd and foreground program, without shell integration... */
  const POLL_MS = 1500;
  /** ...and with it (OSC 7 / 133 report changes as they happen). */
  const POLL_INTEGRATED_MS = 5000;
  /** Polling slows down by this factor while neoDEX isn't the focused app. */
  const UNFOCUSED_FACTOR = 3;
  /** Commands shorter than this don't earn a "finished" badge. */
  const NOTEWORTHY_MS = 5_000;
  /** ...and longer ones bounce the Dock icon when neoDEX isn't focused. */
  const BOUNCE_MS = 30_000;
  /** Rows of scrollback (plus the screen) kept for the next launch. */
  const KEEP_LINES = 1000;
  const RESTORED_RULE = "\x1b[0m\r\n\x1b[2m── restored from last session ──\x1b[0m\r\n";

  let host: HTMLDivElement;
  let term: Terminal | undefined;
  let fit: FitAddon | undefined;
  let search: SearchAddon | undefined;
  let ready = $state(false);
  const pane = $derived(terms.panes[paneId]);

  // ── Find bar ──
  let finding = $state(false);
  let query = $state("");
  let caseSensitive = $state(false);
  let results = $state<{ index: number; count: number } | null>(null);
  let findInput = $state<HTMLInputElement>();

  $effect(() => {
    const t = terminalTheme(ui.theme);
    if (term) term.options.theme = t;
  });

  // Font size and family are shared by all panes (⌘= / ⌘- / ⌘0, the config file).
  $effect(() => {
    const size = termFont.size, family = termFont.family;
    if (!ready || !term || (term.options.fontSize === size && term.options.fontFamily === family)) return;
    term.options.fontSize = size;
    term.options.fontFamily = family;
    if (host.clientWidth && host.clientHeight) fit?.fit();
  });

  // Take keyboard focus when this becomes the focused pane of the visible tab.
  $effect(() => {
    if (ready && term && isVisible(paneId) && activeTab()?.focus === paneId) {
      if (!finding) term.focus();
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

  /** `a` mixed toward `b` by `t` (both #rrggbb); decorations need opaque hex colours. */
  function blend(a: string, b: string, t: number): string {
    const n = (h: string) => { const v = parseInt(h.slice(1), 16); return [(v >> 16) & 255, (v >> 8) & 255, v & 255]; };
    const x = n(a), y = n(b);
    return "#" + x.map((v, i) => Math.round(v + (y[i] - v) * t).toString(16).padStart(2, "0")).join("");
  }

  /** Match highlights in the theme's colours: matches in --warn, the current one in --accent. */
  function searchOptions(incremental: boolean): ISearchOptions {
    const css = getComputedStyle(document.documentElement);
    const hex = (name: string, fallback: string) => {
      const v = css.getPropertyValue(name).trim();
      return /^#[0-9a-f]{6}$/i.test(v) ? v : fallback;
    };
    const bg = hex("--bg", ui.theme.bg), warn = hex("--warn", ui.theme.warn), accent = hex("--accent", ui.theme.accent);
    return {
      caseSensitive,
      incremental,
      decorations: {
        matchBackground: blend(warn, bg, 0.7),
        matchBorder: blend(warn, bg, 0.3),
        matchOverviewRuler: warn,
        activeMatchBackground: blend(accent, bg, 0.5),
        activeMatchBorder: accent,
        activeMatchColorOverviewRuler: accent,
      },
    };
  }

  function runSearch(dir: 1 | -1, incremental = false) {
    if (!search) return;
    if (!query) {
      search.clearDecorations();
      results = null;
      return;
    }
    const opts = searchOptions(incremental);
    if (dir > 0) search.findNext(query, opts);
    else search.findPrevious(query, opts);
  }

  async function openFind() {
    const sel = term?.getSelection() ?? "";
    if (sel && !sel.includes("\n") && sel.length < 200) query = sel;
    finding = true;
    await tick();
    findInput?.focus();
    findInput?.select();
    if (query) runSearch(1, true);
  }

  function closeFind() {
    finding = false;
    results = null;
    search?.clearDecorations();
    term?.focus();
  }

  function toggleCase() {
    caseSensitive = !caseSensitive;
    // The addon only re-highlights for a new search term, not new options: start over.
    search?.clearDecorations();
    runSearch(1, true);
    findInput?.focus();
  }

  function findStep(dir: 1 | -1) {
    if (!finding || !query) return void openFind();
    runSearch(dir);
  }

  function onFindKey(e: KeyboardEvent) {
    if (e.key === "Escape") { e.preventDefault(); closeFind(); }
    else if (e.key === "Enter") { e.preventDefault(); runSearch(e.shiftKey ? -1 : 1); }
  }

  const resultText = $derived(
    !query || !results ? "" : results.count === 0 ? "No matches" : results.index < 0 ? `${results.count}+` : `${results.index + 1}/${results.count}`,
  );

  onMount(() => {
    const t = (term = new Terminal({
      fontFamily: termFont.family,
      fontSize: termFont.size,
      lineHeight: 1.1,
      cursorBlink: true,
      scrollback: 10_000,
      macOptionIsMeta: true,
      allowProposedApi: true,
      theme: terminalTheme(ui.theme),
    }));
    fit = new FitAddon();
    t.loadAddon(fit);
    search = new SearchAddon();
    t.loadAddon(search);
    search.onDidChangeResults(({ resultIndex, resultCount }) => (results = { index: resultIndex, count: resultCount }));
    const serializer = new SerializeAddon();
    t.loadAddon(serializer);
    // Links: ⌘-click opens http(s) URLs in the default browser; a plain click still selects.
    t.loadAddon(new WebLinksAddon(
      (e, uri) => {
        if (e.metaKey && /^https?:\/\//i.test(uri)) invoke("open_path", { path: uri }).catch(() => {});
      },
      {
        hover: (_e, uri) => { host.title = `⌘-click to open ${uri}`; },
        leave: () => { host.title = ""; },
      },
    ));
    t.open(host);
    try {
      const gl = new WebglAddon();
      gl.onContextLoss(() => gl.dispose()); // falls back to the DOM renderer
      t.loadAddon(gl);
    } catch {
      /* WebGL unavailable (or too many contexts): DOM renderer */
    }
    fit.fit();
    // Glyphs drawn before the bundled icon font finished loading were cached without it.
    document.fonts.load(`${termFont.size}px "Symbols Nerd Font Mono"`, "\ue5ff").then(() => t.clearTextureAtlas()).catch(() => {});

    // Output from the last session goes in first, then the new shell's.
    const old = takeRestored(paneId);
    if (old) t.write(old + RESTORED_RULE);

    // Scrollback for the next launch, serialized only when it changed.
    let saved = "", stale = true, activeAt = 0;
    const scrollback = () => {
      if (stale) {
        // Trailing blank rows and the final cursor move add nothing to restore.
        saved = serializer.serialize({ scrollback: KEEP_LINES, excludeAltBuffer: true, excludeModes: true })
          .replace(/(\s|\x1b\[\d*[ABCDG]|\x1b\[0?m)+$/, "");
        stale = false;
      }
      return saved;
    };

    // ── Prompt marks (OSC 133) ──
    const prompts: IMarker[] = [];
    let lastExit = 0;
    /** ⌘↑ / ⌘↓: scroll to the previous / next prompt above / below the top of the view. */
    const jumpPrompt = (dir: 1 | -1) => {
      for (let i = prompts.length - 1; i >= 0; i--) if (prompts[i].isDisposed) prompts.splice(i, 1);
      const top = t.buffer.active.viewportY;
      const lines = prompts.map((m) => m.line);
      const target = dir < 0 ? lines.filter((l) => l < top).at(-1) : lines.find((l) => l > top);
      if (target !== undefined) t.scrollToLine(target);
      else if (dir > 0) t.scrollToBottom();
    };
    const markPrompt = () => {
      if (t.buffer.active.type !== "normal") return;
      const marker = t.registerMarker(0);
      if (!marker) return;
      prompts.push(marker);
      if (prompts.length > 5000) prompts.splice(0, prompts.length - 5000);
      if (!lastExit) return;
      // The previous command failed: a small red mark in the margin beside this prompt.
      const code = lastExit;
      t.registerDecoration({ marker, x: 0, width: 1, height: 1 })?.onRender((el) => {
        el.classList.add("prompt-failed");
        el.title = `exit ${code}`;
      });
    };

    views.set(paneId, {
      term: t,
      focus: () => t.focus(),
      find: openFind,
      findStep,
      scrollback,
      activeAt: () => activeAt,
    });
    ready = true;

    let id: number | undefined;
    let alive = true;
    /** The shell reports itself (OSC 7 / 133): trust that over polling. */
    let integrated = false;
    /** Between OSC 133;C and 133;D. */
    let running = false;
    /** Host of the first OSC 7: later ones from other hosts (an ssh session) are ignored. */
    let cwdHost: string | undefined;
    let outputSincePoll = false;

    const setCwd = (cwd: string) => {
      const p = terms.panes[paneId];
      if (p && cwd && cwd !== p.cwd) { p.cwd = cwd; noteDir(cwd); }
    };

    const poll = async () => {
      const p = terms.panes[paneId];
      if (id === undefined || !p) return;
      outputSincePoll = false;
      const s = await invoke<{ cwd: string | null; program: string | null } | null>("pty_state", { id }).catch(() => null);
      if (!s || !alive) return;
      if (s.cwd) setCwd(s.cwd);
      if (integrated) {
        // The prompt marks say when a command runs; polling only names the program.
        if (!running) p.program = null;
        else if (s.program) p.program = s.program;
        return;
      }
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

    // Poll visible panes on a timer (slower with integration or while neoDEX is in the
    // background). Hidden tabs aren't polled; without integration they're checked only after
    // they print something (a finished command prints the next prompt).
    let timer: ReturnType<typeof setTimeout> | undefined;
    const schedule = () => {
      const ms = (integrated ? POLL_INTEGRATED_MS : POLL_MS) * (document.hasFocus() ? 1 : UNFOCUSED_FACTOR);
      timer = setTimeout(() => {
        if (!alive) return;
        if (isVisible(paneId) || (!integrated && outputSincePoll)) poll();
        schedule();
      }, ms);
    };

    const onData = new Channel<ArrayBuffer | number[]>();
    let ran = false;
    onData.onmessage = (chunk) => {
      t.write(new Uint8Array(chunk));
      stale = true;
      outputSincePoll = true;
      activeAt = Date.now();
      noteOutput();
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

    // ⌘↑ / ⌘↓ jump between prompts. Find and font-size shortcuts are handled by the app (or
    // the menu); keep xterm from sending them to the shell as escape sequences.
    t.attachCustomKeyEventHandler((e) => {
      if (!e.metaKey || e.ctrlKey || e.altKey) return true;
      if (e.key === "ArrowUp" || e.key === "ArrowDown") {
        if (e.type === "keydown" && !e.shiftKey) {
          e.preventDefault();
          jumpPrompt(e.key === "ArrowUp" ? -1 : 1);
        }
        return false;
      }
      return !["f", "g", "=", "+", "-", "0"].includes(e.key.toLowerCase());
    });

    t.onData((data) => {
      if (id === undefined) return;
      invoke("pty_write", { id, data }).catch(() => {});
      // After Enter, pick up `cd` quickly (integrated shells report it themselves) and refresh
      // the file panel once the command has run.
      if (data.includes("\r")) {
        if (!integrated) setTimeout(poll, 200);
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
    // OSC 7: the shell's folder, as file://host/url-encoded-path.
    t.parser.registerOscHandler(7, (d) => {
      const m = /^file:\/\/([^/]*)(\/.*)$/.exec(d);
      if (!m) return true;
      cwdHost ??= m[1];
      if (m[1] !== cwdHost) return true;
      try { setCwd(decodeURIComponent(m[2])); } catch { /* malformed escape */ }
      return true;
    });
    // OSC 133 (FinalTerm semantic prompts): A prompt, C command starts, D;<status> it ended.
    t.parser.registerOscHandler(133, (d) => {
      const [kind, arg] = d.split(";");
      const p = terms.panes[paneId];
      if (!integrated) {
        integrated = true;
        clearTimeout(timer);
        schedule();
      }
      if (kind === "A") {
        markPrompt();
        lastExit = 0;
        running = false;
      } else if (kind === "C") {
        running = true;
        if (p) p.startedAt = Date.now();
        setTimeout(() => running && alive && poll(), 300); // name the program
      } else if (kind === "D") {
        const code = Number(arg) || 0;
        lastExit = code;
        if (running && p) {
          const took = Date.now() - p.startedAt;
          if (took >= NOTEWORTHY_MS) {
            const what = p.program ?? "Command";
            alert("done", `${what} ${code ? `failed (exit ${code})` : "finished"} after ${Math.round(took / 1000)}s`);
            if (took >= BOUNCE_MS) bounce();
          }
        }
        running = false;
        if (p) p.program = null;
      }
      return true;
    });
    t.textarea?.addEventListener("focus", () => {
      if (activeTab()?.focus !== paneId || !isVisible(paneId)) focusPane(paneId);
      else clearSeen(paneId);
    });

    schedule();
    const ro = new ResizeObserver(() => { if (host.clientWidth && host.clientHeight) fit?.fit(); });
    ro.observe(host);

    return () => {
      alive = false;
      clearTimeout(timer);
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
  {#if finding}
    <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
    <div class="find" role="search" onmousedown={(e) => e.stopPropagation()}>
      <input bind:this={findInput} bind:value={query} placeholder="Find" aria-label="Find in scrollback" spellcheck="false"
        autocomplete="off" oninput={() => runSearch(1, true)} onkeydown={onFindKey} />
      <span class="count" class:none={results?.count === 0} aria-live="polite">{resultText}</span>
      <button class="case" class:on={caseSensitive} aria-pressed={caseSensitive} title="Match case"
        onclick={toggleCase}>Aa</button>
      <button title="Previous match (⇧↩ / ⇧⌘G)" aria-label="Previous match" onclick={() => runSearch(-1)}>↑</button>
      <button title="Next match (↩ / ⌘G)" aria-label="Next match" onclick={() => runSearch(1)}>↓</button>
      <button title="Close (Esc)" aria-label="Close find" onclick={closeFind}><Icon name="close" size={10} /></button>
    </div>
  {/if}
</div>

<style>
  /* Padding goes here, not on .term: the fit addon sizes rows and columns from .term's
     height and width, which with border-box would include the padding and clip the last row. */
  .wrap { position: relative; width: 100%; height: 100%; min-height: 0; padding: 6px 8px; }
  .term { width: 100%; height: 100%; }
  /* A prompt whose previous command failed: a short red bar in the left padding. */
  .term :global(.prompt-failed) {
    width: 3px !important; margin-left: -6px; border-radius: 1px; background: var(--danger);
  }
  .find {
    position: absolute; top: 8px; right: 18px; z-index: 10; display: flex; align-items: center; gap: 2px;
    padding: 3px; background: var(--bg); border: 1px solid var(--line-hi); box-shadow: 0 4px 16px rgba(0, 0, 0, .35);
    font: var(--fs-meta) var(--label);
  }
  .find input {
    width: 180px; padding: 3px 6px; background: transparent; color: var(--text); border: 1px solid var(--line);
    font: var(--fs-meta) var(--mono); outline: none;
  }
  .find input:focus { border-color: var(--accent); }
  .count { min-width: 56px; padding: 0 6px; text-align: right; color: var(--muted); font-variant-numeric: tabular-nums; white-space: nowrap; }
  .count.none { color: var(--warn); }
  .find button {
    display: flex; align-items: center; justify-content: center; min-width: 22px; height: 22px; padding: 0 4px;
    background: none; border: 1px solid transparent; color: var(--muted); font: inherit; cursor: pointer;
  }
  .find button:hover { color: var(--text); border-color: var(--line); }
  .find .case.on { color: var(--accent); border-color: var(--accent); background: var(--accent-faint); }
</style>

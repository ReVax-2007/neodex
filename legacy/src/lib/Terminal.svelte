<script lang="ts">
  import { onMount, tick, untrack } from "svelte";
  import { Terminal, type IMarker } from "@xterm/xterm";
  import { FitAddon } from "@xterm/addon-fit";
  import { WebglAddon } from "@xterm/addon-webgl";
  import { SearchAddon, type ISearchOptions } from "@xterm/addon-search";
  import { WebLinksAddon } from "@xterm/addon-web-links";
  import { SerializeAddon } from "@xterm/addon-serialize";
  import { Unicode11Addon } from "@xterm/addon-unicode11";
  import { ImageAddon } from "@xterm/addon-image";
  import { Channel, invoke } from "@tauri-apps/api/core";
  import { getCurrentWindow, UserAttentionType } from "@tauri-apps/api/window";
  import { listen } from "@tauri-apps/api/event";
  import { terminalTheme } from "./themes";
  import { loadTheme, openFile, session, ui } from "./state.svelte";
  import { findPaths, resolvePath } from "./paths";
  import {
    activeTab, clearSeen, closePane, focusPane, home, leaves, tabOf, tabTitle, isVisible, isWatched, noteDir, noteOutput, takeRestored, termFont, termOpts, terms, views, moving,
  } from "./terms.svelte";
  import Icon from "./Icon.svelte";
  import { confirm } from "./confirm.svelte";
  import { boundAction, settings } from "./config.svelte";
  import { matchProfile, sshHost } from "./profiles";
  import { ligatureRanges } from "./ligatures";
  import type { Theme } from "./themes";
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

  // A [[profiles]] entry for this pane's ssh host or folder: its theme and tab colour.
  const profile = $derived(matchProfile(settings.state?.config.profiles ?? [], {
    cwd: pane?.cwd ?? "", host: sshHost(pane?.command), home: home(),
  }));
  let profileTheme = $state<Theme | null>(null);
  $effect(() => {
    const spec = profile?.theme;
    const p = untrack(() => terms.panes[paneId]);
    if (p) p.tabColor = profile?.tabColor ?? null;
    if (!spec) { profileTheme = null; return; }
    let current = true;
    loadTheme(spec).then((t) => { if (current) profileTheme = t; }).catch(() => { if (current) profileTheme = null; });
    return () => { current = false; };
  });

  $effect(() => {
    const t = terminalTheme(profileTheme ?? ui.theme, termOpts.opacity);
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

  // Cursor, scrollback and ⌥ behaviour from the config file.
  $effect(() => {
    const o = { cursorStyle: termOpts.cursorStyle, cursorBlink: termOpts.cursorBlink, scrollback: termOpts.scrollback, macOptionIsMeta: termOpts.optionAsAlt };
    if (!ready || !term) return;
    for (const [k, v] of Object.entries(o) as [keyof typeof o, never][]) if (term.options[k] !== v) term.options[k] = v;
  });

  // Font ligatures (config): draw sequences like => and != together, for fonts that have them.
  $effect(() => {
    const on = termOpts.ligatures;
    if (!ready || !term || !on) return;
    const t = term;
    const id = t.registerCharacterJoiner(ligatureRanges);
    t.refresh(0, t.rows - 1);
    return () => { t.deregisterCharacterJoiner(id); t.refresh(0, t.rows - 1); };
  });

  /** The visual bell: the pane's edge flashes briefly. */
  let bell = $state(false);

  /** An OSC 8 link: web pages in the browser, file:// in a tab (or Finder for folders). */
  function openUri(uri: string) {
    if (/^https?:\/\//i.test(uri)) return void invoke("open_path", { path: uri }).catch(() => {});
    const m = /^file:\/\/[^/]*(\/[^#?]*)/i.exec(uri);
    if (!m) return;
    let path: string;
    try { path = decodeURIComponent(m[1]); } catch { return; }
    invoke<(string | null)[]>("path_kinds", { paths: [path] }).then(([kind]) => {
      if (kind === "file") openFile(path);
      else if (kind === "dir") invoke("open_path", { path }).catch(() => {});
    }).catch(() => {});
  }

  /** A short message over the pane ("Copied 12 lines"). */
  let flash = $state("");
  let flashTimer: ReturnType<typeof setTimeout> | undefined;
  function showFlash(text: string) {
    flash = text;
    clearTimeout(flashTimer);
    flashTimer = setTimeout(() => (flash = ""), 1600);
  }

  // Take keyboard focus when this becomes the focused pane of the visible tab.
  $effect(() => {
    if (ready && term && isVisible(paneId) && activeTab()?.focus === paneId) {
      if (!finding) term.focus();
      clearSeen(paneId);
    }
  });

  /** While neoDEX is in the background: bounce the Dock icon and post a notification. */
  function bounce(note: string) {
    if (document.hasFocus()) return;
    getCurrentWindow().requestUserAttention(UserAttentionType.Informational).catch(() => {});
    if (!termOpts.notifications) return;
    const p = terms.panes[paneId];
    const where = p ? tabTitle(tabOf(paneId) ?? { id: 0, name: "", layout: { pane: paneId }, focus: paneId }) : "neoDEX";
    invoke("notify", { title: `neoDEX · ${where}`, body: note }).catch(() => {});
  }

  function alert(kind: "done" | "attention", note: string) {
    const p = terms.panes[paneId];
    if (!p || isWatched(paneId)) return;
    if (p.alert !== "attention") p.alert = kind; // attention outranks done
    p.note = note;
    if (kind === "attention") bounce(note);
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
      cursorStyle: termOpts.cursorStyle,
      cursorBlink: termOpts.cursorBlink,
      scrollback: termOpts.scrollback,
      macOptionIsMeta: termOpts.optionAsAlt,
      allowProposedApi: true,
      theme: terminalTheme(ui.theme, termOpts.opacity),
      allowTransparency: true,
    }));
    fit = new FitAddon();
    t.loadAddon(fit);
    search = new SearchAddon();
    t.loadAddon(search);
    search.onDidChangeResults(({ resultIndex, resultCount }) => (results = { index: resultIndex, count: resultCount }));
    const serializer = new SerializeAddon();
    t.loadAddon(serializer);
    // Emoji and other wide characters take two cells, as the shell and lsd/starship expect.
    t.loadAddon(new Unicode11Addon());
    t.unicode.activeVersion = "11";
    // Pictures in the terminal: iTerm2's inline images (imgcat) and Sixel.
    t.loadAddon(new ImageAddon({ storageLimit: 64 }));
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
    // OSC 8 hyperlinks (ls --hyperlink, delta, compilers): ⌘-click, like plain URLs.
    t.options.linkHandler = {
      activate: (e, uri) => { if (e.metaKey) openUri(uri); },
      hover: (_e, uri) => { host.title = `⌘-click to open ${uri}`; },
      leave: () => { host.title = ""; },
      allowNonHttpProtocols: true,
    };
    // File paths in the output (src/lib/foo.ts:42, ~/notes.md, /etc/hosts): ⌘-click opens a
    // file in a tab here, at the line if one is given, and a folder in Finder.
    t.registerLinkProvider({
      provideLinks(y, done) {
        const line = t.buffer.active.getLine(y - 1);
        if (!line) return done(undefined);
        const text = line.translateToString(true);
        const found = findPaths(text);
        if (!found.length) return done(undefined);
        const base = terms.panes[paneId]?.cwd || "";
        const abs = found.map((f) => resolvePath(f.path, base, home()));
        invoke<(string | null)[]>("path_kinds", { paths: abs })
          .then((kinds) => done(found.flatMap((f, i) => {
            const kind = kinds[i];
            if (!kind) return [];
            return [{
              range: { start: { x: f.start + 1, y }, end: { x: f.end, y } },
              text: f.text,
              decorations: { underline: true, pointerCursor: true },
              activate: (e: MouseEvent) => {
                if (!e.metaKey) return;
                if (kind === "file") openFile(abs[i], f.line);
                else invoke("open_path", { path: abs[i] }).catch(() => {});
              },
              hover: () => { host.title = `⌘-click to open ${abs[i]}${f.line ? ` at line ${f.line}` : ""}`; },
              leave: () => { host.title = ""; },
            }];
          })))
          .catch(() => done(undefined));
      },
    });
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
    // A tab moved from another window brings its screen as it was; otherwise this is output
    // from the last launch.
    const adopt = terms.panes[paneId]?.adopt;
    const old = takeRestored(paneId);
    if (old) t.write(adopt === undefined ? old + RESTORED_RULE : old);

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

    // ── Output of the last command: from where 133;C found the cursor to where 133;D did ──
    // Shells send C after the newline that ends the command line; if one sends it before,
    // skip the rest of that line.
    let outStart: IMarker | undefined, outEnd: IMarker | undefined, outStartSkip = 0, outEndX = 0;
    const lastOutput = (): string | null => {
      if (!outStart || !outEnd || outStart.isDisposed || outEnd.isDisposed) return null;
      const buf = t.buffer.active;
      const lines: string[] = [];
      for (let y = outStart.line + outStartSkip; y <= outEnd.line; y++) {
        const line = buf.getLine(y);
        if (!line) break;
        const text = line.translateToString(true, 0, y === outEnd.line ? outEndX : undefined);
        if (line.isWrapped && lines.length) lines[lines.length - 1] += text;
        else lines.push(text);
      }
      while (lines.length && !lines.at(-1)) lines.pop();
      return lines.join("\n");
    };

    views.set(paneId, {
      term: t,
      focus: () => t.focus(),
      find: openFind,
      findStep,
      scrollback,
      detach: async () => {
        if (id === undefined) return null;
        const pty = id;
        await invoke("pty_detach", { id: pty });
        await new Promise<void>((r) => t.write("", r)); // what already arrived is on screen
        return { pty, screen: serializer.serialize({ scrollback: KEEP_LINES }) };
      },
      activeAt: () => activeAt,
      clear: () => { t.clear(); noteOutput(); },
      copyLastOutput: () => {
        const out = lastOutput();
        if (out === null) return showFlash(integrated ? "No finished command yet" : "Needs shell integration (zsh, bash or fish)");
        if (!out) return showFlash("The last command printed nothing");
        const n = out.split("\n").length;
        navigator.clipboard.writeText(out)
          .then(() => showFlash(`Copied ${n} line${n === 1 ? "" : "s"} of output`))
          .catch(() => showFlash("Couldn't copy to the clipboard"));
      },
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
    let titleWhileRunning = false;

    const setCwd = (cwd: string) => {
      const p = terms.panes[paneId];
      if (p && cwd && cwd !== p.cwd) { p.cwd = cwd; noteDir(cwd); }
    };

    const poll = async () => {
      const p = terms.panes[paneId];
      if (id === undefined || !p) return;
      outputSincePoll = false;
      const s = await invoke<{ cwd: string | null; program: string | null; command?: string[] | null } | null>("pty_state", { id }).catch(() => null);
      if (!s || !alive) return;
      if (s.cwd) setCwd(s.cwd);
      if (integrated) {
        // The prompt marks say when a command runs; polling only names the program.
        if (!running) { p.program = null; p.command = null; }
        else if (s.program) { p.program = s.program; p.command = s.command ?? null; }
        return;
      }
      p.command = s.command ?? null;
      if (s.program && !p.program) p.startedAt = Date.now();
      if (!s.program && p.program) {
        const took = Date.now() - p.startedAt;
        if (took >= NOTEWORTHY_MS) {
          const note = `${p.program} finished after ${Math.round(took / 1000)}s`;
          alert("done", note);
          if (took >= BOUNCE_MS) bounce(note);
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
    // Flow control: when xterm falls behind (cat of a huge log), pause the shell's output at
    // the source until it catches up, so the window stays responsive and ^C works.
    let pending = 0, paused = false;
    const HIGH = 2 * 1024 * 1024, LOW = 256 * 1024;
    onData.onmessage = (chunk) => {
      const bytes = new Uint8Array(chunk);
      pending += bytes.length;
      if (!paused && pending > HIGH && id !== undefined) { paused = true; invoke("pty_pause", { id, paused: true }).catch(() => {}); }
      t.write(bytes, () => {
        pending -= bytes.length;
        if (paused && pending < LOW && id !== undefined) { paused = false; invoke("pty_pause", { id, paused: false }).catch(() => {}); }
      });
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
    const start = adopt !== undefined
      ? invoke("pty_attach", { id: adopt, onData }).then(() => {
          const p = terms.panes[paneId];
          if (p) delete p.adopt;
          // A program drawing full-screen (vim, htop) redraws on a size change.
          invoke("pty_resize", { id: adopt, cols, rows: Math.max(1, rows - 1) }).catch(() => {});
          return adopt;
        })
      : invoke<number>("pty_spawn", { cols, rows, cwd: pane?.startCwd ?? null, pane: paneId, onData });
    start
      .then((sid) => {
        if (!alive) return void invoke("pty_kill", { id: sid }).catch(() => {});
        id = sid;
        const p = terms.panes[paneId];
        if (p) p.pty = sid;
        poll();
        if (adopt !== undefined || t.cols !== cols || t.rows !== rows) invoke("pty_resize", { id, cols: t.cols, rows: t.rows }).catch(() => {});
      })
      .catch((e) => t.write(`\r\n\x1b[31mfailed to start shell: ${e}\x1b[0m\r\n`));

    // The shell exited (`exit`, Ctrl-D): close the pane. The core quits neoDEX when the last
    // shell exits, unless files are unsaved (closePane then opens a fresh tab).
    const unExit = listen<number>("pty-exit", (e) => {
      if (e.payload !== id) return;
      id = undefined;
      closePane(paneId);
    });

    // ⌘↑ / ⌘↓ jump between prompts. Keys bound to actions or text (the menu's shortcuts and
    // config.toml's [keybindings]) are the app's: keep xterm from sending them to the shell.
    t.attachCustomKeyEventHandler((e) => {
      if (e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && (e.key === "ArrowUp" || e.key === "ArrowDown")) {
        if (e.type === "keydown") { e.preventDefault(); jumpPrompt(e.key === "ArrowUp" ? -1 : 1); }
        return false;
      }
      return !boundAction(e);
    });

    // Copy on select (config).
    t.onSelectionChange(() => {
      if (termOpts.copyOnSelect && t.hasSelection()) navigator.clipboard.writeText(t.getSelection()).catch(() => {});
    });

    // Paste protection: several lines into a shell without bracketed paste would run each line
    // as it arrives. Ask first, showing what would run.
    host.addEventListener("paste", (e) => {
      const text = e.clipboardData?.getData("text/plain") ?? "";
      if (!termOpts.pasteProtection || t.modes.bracketedPasteMode || !/[\r\n]/.test(text.replace(/[\r\n]+$/, ""))) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      const lines = text.replace(/[\r\n]+$/, "").split(/\r\n|\r|\n/);
      confirm({
        title: `Paste ${lines.length} lines?`,
        detail: lines.length > 40 ? [...lines.slice(0, 40), `… and ${lines.length - 40} more`].join("\n") : lines.join("\n"),
        ok: "Paste",
      }).then((ok) => { if (ok) t.paste(text); t.focus(); });
    }, true);

    t.onData((data) => {
      if (id === undefined) return;
      invoke("pty_write", { id, data }).catch(() => {});
      // Broadcast: the same keys to the tab's other panes.
      const tab = tabOf(paneId);
      if (tab?.broadcast) {
        for (const other of leaves(tab.layout)) {
          const pty = other !== paneId ? terms.panes[other]?.pty : undefined;
          if (pty !== undefined) invoke("pty_write", { id: pty, data }).catch(() => {});
        }
      }
      // After Enter, pick up `cd` quickly (integrated shells report it themselves) and refresh
      // the file panel once the command has run.
      if (data.includes("\r")) {
        if (!integrated) setTimeout(poll, 200);
        setTimeout(() => session.tick++, 700);
      }
    });
    t.onResize(({ cols, rows }) => id !== undefined && invoke("pty_resize", { id, cols, rows }).catch(() => {}));
    t.onBell(() => {
      alert("attention", "Bell");
      bell = false;
      requestAnimationFrame(() => (bell = true));
      setTimeout(() => (bell = false), 250);
    });
    // Titles programs set (OSC 0 / 2). One set while a command runs (vim, ssh) is dropped
    // when it ends, unless the shell sets its own.
    t.onTitleChange((title) => {
      const p = terms.panes[paneId];
      if (!p) return;
      p.title = title.trim().slice(0, 80);
      titleWhileRunning = running;
    });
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
    // OSC 52: a program sets the clipboard (vim, tmux and remote shells over ssh use this to
    // copy). Writing only: a program can never read the clipboard this way.
    t.parser.registerOscHandler(52, (d) => {
      const data = d.slice(d.indexOf(";") + 1);
      if (!data || data === "?" || data.length > 1_000_000) return true;
      try {
        const bytes = Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
        navigator.clipboard.writeText(new TextDecoder().decode(bytes)).catch(() => {});
      } catch { /* not base64 */ }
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
        if (t.buffer.active.type === "normal") { outStart?.dispose(); outEnd?.dispose(); outEnd = undefined; outStart = t.registerMarker(0); outStartSkip = t.buffer.active.cursorX > 0 ? 1 : 0; }
        if (p) p.startedAt = Date.now();
        setTimeout(() => running && alive && poll(), 300); // name the program
      } else if (kind === "D") {
        const code = Number(arg) || 0;
        lastExit = code;
        if (outStart && !outEnd && t.buffer.active.type === "normal") { outEnd = t.registerMarker(0); outEndX = t.buffer.active.cursorX; }
        if (running && p) {
          const took = Date.now() - p.startedAt;
          if (took >= NOTEWORTHY_MS) {
            const what = p.program ?? "Command";
            const note = `${what} ${code ? `failed (exit ${code})` : "finished"} after ${Math.round(took / 1000)}s`;
            alert("done", note);
            if (took >= BOUNCE_MS) bounce(note);
          }
        }
        running = false;
        if (p) { p.program = null; p.command = null; if (titleWhileRunning) p.title = ""; }
        titleWhileRunning = false;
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
      // A pane moving to another window keeps its shell.
      if (id !== undefined && !moving.delete(paneId)) invoke("pty_kill", { id }).catch(() => {});
      if (session.id === id) session.id = undefined;
      t.dispose();
      term = undefined;
    };
  });
</script>

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="wrap" class:bell class:broadcast={tabOf(paneId)?.broadcast} onmousedown={() => focusPane(paneId)}>
  <div class="term" bind:this={host}></div>
  {#if flash}<div class="flash" role="status">{flash}</div>{/if}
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
  .wrap::after { content: ""; position: absolute; inset: 0; pointer-events: none; border: 2px solid transparent; transition: border-color .25s; }
  .wrap.bell::after { border-color: var(--warn); transition: none; }
  .wrap.broadcast::after { border-color: var(--danger); border-style: dashed; }
  .term { width: 100%; height: 100%; }
  /* A prompt whose previous command failed: a short red bar in the left padding. */
  .term :global(.prompt-failed) {
    width: 3px !important; margin-left: -6px; border-radius: 1px; background: var(--danger);
  }
  .flash {
    position: absolute; top: 8px; left: 50%; transform: translateX(-50%); z-index: 10; pointer-events: none;
    padding: 4px 10px; background: var(--bg); border: 1px solid var(--accent); color: var(--accent);
    font: var(--fs-meta) var(--label); animation: fade .15s var(--ease-out);
  }
  @keyframes fade { from { opacity: 0; } }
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

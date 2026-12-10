<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { getCurrentWebview } from "@tauri-apps/api/webview";
  import { getCurrentWebviewWindow } from "@tauri-apps/api/webviewWindow";
  import TermArea from "./lib/TermArea.svelte";
  import Icon from "./lib/Icon.svelte";
  import SystemPanel from "./lib/SystemPanel.svelte";
  import NetworkPanel from "./lib/NetworkPanel.svelte";
  import FilesPanel from "./lib/FilesPanel.svelte";
  import ApprovalPopup from "./lib/ApprovalPopup.svelte";
  import QuitPrompt from "./lib/QuitPrompt.svelte";
  import ConfirmPrompt from "./lib/ConfirmPrompt.svelte";
  import CommandPalette from "./lib/CommandPalette.svelte";
  import FolderMenu from "./lib/FolderMenu.svelte";
  import { loadApps } from "./lib/places.svelte";
  import { confirm } from "./lib/confirm.svelte";
  import { boundAction, isShown, settings, watchConfig } from "./lib/config.svelte";
  import ClaudePanel from "./lib/ClaudePanel.svelte";
  import FileViewer from "./lib/FileViewer.svelte";
  import TasksView from "./lib/TasksView.svelte";
  import TaskPanel from "./lib/TaskPanel.svelte";
  import AboutPanel from "./lib/AboutPanel.svelte";
  import CommandsPanel from "./lib/CommandsPanel.svelte";
  import { THEMES, THEME_GROUPS } from "./lib/themes";
  import logo from "../src-tauri/icons/logo-source.jpg";
  import { TASKS_TAB, TERMINAL_TAB, drag, insertPaths, requestClose, sendInput, session, setTheme, tabs, toggleTerminalOnly, ui } from "./lib/state.svelte";
  import { isOverdue, taskStore, watchTasks } from "./lib/tasks.svelte";
  import {
    leaves, setConfigFont, closeCurrent, isMainWindow, adoptTab, newWindow, moveTabToNewWindow, okToCloseWindow, moveTab, type WindowStart, closeTab, cyclePane, focusedPane, newTab, restore, save, saveScrollback, selectTab, snapshot, split, tabNotes, tabState,
    tabTitle, termOpts, terms, toggleZoom, views, zoomFont, reopenClosed, toggleBroadcast, equalize, focusDir, resizePane,
  } from "./lib/terms.svelte";
  import { serveCli } from "./lib/cli";

  let palette = $state(false);
  let renaming = $state<number | null>(null);
  let dropping = $state(false);

  onMount(() => {
    const stops = [watchTasks(), serveCli(), watchConfig((s) => {
      setConfigFont(s.config.fontFamily, s.config.fontSize);
      const c = s.config;
      Object.assign(termOpts, {
        cursorStyle: c.cursorStyle ?? "block", cursorBlink: c.cursorBlink ?? true, scrollback: c.scrollbackLines ?? 10_000,
        copyOnSelect: c.copyOnSelect ?? false, optionAsAlt: c.optionAsAlt ?? true, pasteProtection: c.pasteProtection ?? true,
        notifications: c.notifications ?? true, opacity: c.backgroundOpacity ?? 1, ligatures: c.fontLigatures ?? false,
      });
      document.documentElement.style.setProperty("--alpha", String(termOpts.opacity));
      // The file's theme applies at launch and whenever the file changes; the picker can still switch until then.
      if (s.config.theme && s.config.theme !== ui.theme.id) setTheme(s.config.theme).then((err) => (settings.notice = err));
    })];
    loadApps();
    // The first window brings back the last session; others open with what they were made
    // for: a tab moved here, or a shell (⌘N).
    // Then folders, scripts and ssh:// links opened with neoDEX while it was starting.
    if (isMainWindow) invoke<string>("get_start_dir").catch(() => "").then((dir) => {
      restore(dir);
      invoke<OpenRequest[]>("opens_take").catch(() => []).then((rs) => rs.forEach(openRequest));
    });
    else invoke<WindowStart | null>("window_adopt").catch(() => null).then((w) => {
      if (w?.tab) adoptTab(w.tab);
      if (!terms.tabs.length) newTab(w?.cwd ?? null);
      terms.ready = true;
    });
    // Sent to the focused window only.
    const win = getCurrentWebviewWindow();
    const unMenu = win.listen<string>("menu", (e) => menuAction(e.payload));
    // `neodex [dir]` while neoDEX is open, a folder from Finder, a script, an ssh:// link.
    const unRun = win.listen<OpenRequest>("open-request", (e) => openRequest(e.payload));
    // The window's close button, with other windows open: close just this one, asking first.
    const unClose = win.listen("window-close-requested", async () => {
      if (await okToCloseWindow()) invoke("window_close").catch(() => {});
    });
    // The toggle hotkey couldn't be registered, and so on.
    const unNotice = listen<string>("config-notice", (e) => (settings.notice = e.payload));
    // Files dropped from Finder anywhere on the window: type their paths into the focused pane.
    const unDrop = getCurrentWebview().onDragDropEvent((e) => {
      const p = e.payload;
      if (p.type === "enter") dropping = p.paths.length > 0;
      else if (p.type === "leave") dropping = false;
      else if (p.type === "drop") { dropping = false; insertPaths(p.paths); }
    });
    // Pane output is saved for the next launch: now and then, and when quitting or reloading.
    const unQuit = listen("before-quit", () => saveScrollback(true));
    const sbTimer = setInterval(() => saveScrollback(), 30_000);
    const onHide = () => saveScrollback(true);
    addEventListener("pagehide", onHide);
    return () => {
      stops.forEach((f) => f()); unMenu.then((f) => f()); unDrop.then((f) => f()); unQuit.then((f) => f()); unNotice.then((f) => f());
      unRun.then((f) => f()); unClose.then((f) => f());
      clearInterval(sbTimer); removeEventListener("pagehide", onHide);
    };
  });

  const overdue = $derived((taskStore.data?.tasks ?? []).filter((t) => isOverdue(t, taskStore.now)).length);

  // The focused pane is "the terminal" for the file panel, path drops, folder clicks…
  $effect(() => {
    const p = focusedPane();
    session.id = p?.pty;
    if (p?.cwd) session.cwd = p.cwd;
  });

  // Save tabs, splits and folders (debounced) so they come back on the next launch.
  let saveTimer: ReturnType<typeof setTimeout> | undefined;
  $effect(() => {
    if (!terms.ready) return;
    const json = snapshot();
    clearTimeout(saveTimer);
    saveTimer = setTimeout(() => save(json), 500);
  });

  /** Center tabs in strip order: terminal tabs, TASKS, files. */
  function cycleTab(by: number) {
    const order = [...terms.tabs.map((t) => `t:${t.id}`), TASKS_TAB, ...tabs.files];
    const cur = ui.tab === TERMINAL_TAB ? `t:${terms.active}` : ui.tab;
    const next = order[(order.indexOf(cur) + by + order.length) % order.length];
    if (next.startsWith("t:")) selectTab(Number(next.slice(2)));
    else ui.tab = next;
  }

  function menuAction(id: string) {
    const pane = focusedPane();
    switch (id) {
      case "new-tab": newTab(); break;
      case "new-window": newWindow(); break;
      case "move-tab-to-window": if (ui.tab === TERMINAL_TAB) moveTabToNewWindow(terms.active); break;
      case "secure-input": invoke("secure_input_toggle").catch(() => {}); break;
      case "make-default": makeDefault(); break;
      case "split-right": if (pane) split(pane.id, "row"); break;
      case "split-down": if (pane) split(pane.id, "col"); break;
      case "close": closeCurrent(); break;
      case "palette": palette = !palette; break;
      case "next-tab": cycleTab(1); break;
      case "prev-tab": cycleTab(-1); break;
      case "find": if (pane && ui.tab === TERMINAL_TAB) views.get(pane.id)?.find(); break;
      case "find-next": if (pane && ui.tab === TERMINAL_TAB) views.get(pane.id)?.findStep(1); break;
      case "find-prev": if (pane && ui.tab === TERMINAL_TAB) views.get(pane.id)?.findStep(-1); break;
      case "font-bigger": zoomFont(1); break;
      case "font-smaller": zoomFont(-1); break;
      case "font-reset": zoomFont(0); break;
      case "terminal-only": toggleTerminalOnly(); break;
      case "zoom-pane": if (ui.tab === TERMINAL_TAB) toggleZoom(); break;
      case "clear": if (pane && ui.tab === TERMINAL_TAB) views.get(pane.id)?.clear(); break;
      case "copy-output": if (pane && ui.tab === TERMINAL_TAB) views.get(pane.id)?.copyLastOutput(); break;
      case "reopen": reopenClosed(); break;
      case "broadcast": if (ui.tab === TERMINAL_TAB) toggleBroadcast(); break;
      case "equalize": if (ui.tab === TERMINAL_TAB) equalize(); break;
      case "next-pane": if (ui.tab === TERMINAL_TAB) cyclePane(1); break;
      case "prev-pane": if (ui.tab === TERMINAL_TAB) cyclePane(-1); break;
      case "pane-left": case "pane-right": case "pane-up": case "pane-down":
        if (ui.tab === TERMINAL_TAB) focusDir(id.slice(5) as "left"); break;
      case "resize-left": case "resize-right": case "resize-up": case "resize-down":
        if (ui.tab === TERMINAL_TAB) resizePane(id.slice(7) as "left"); break;
    }
  }

  // Every shortcut (the defaults with config.toml's [keybindings]) is matched here as well as
  // in the menu: the browser preview has no menu, and in the app a key handled here (default
  // prevented) doesn't reach the menu as well. Keys an editor already handled (its own ⌘F)
  // are left alone. ⌘1–9 and ⌃⌘F are fixed.
  async function onKey(e: KeyboardEvent) {
    if (e.defaultPrevented) return;
    const action = boundAction(e);
    if (action?.startsWith("text:")) {
      // Typed text goes to the terminal only when it has the keyboard.
      if (!document.activeElement?.classList.contains("xterm-helper-textarea")) return;
      e.preventDefault();
      sendInput(action.slice(5));
      return;
    }
    if (action) {
      e.preventDefault();
      menuAction(action);
      return;
    }
    if (!e.metaKey || e.altKey) return;
    if (e.ctrlKey && e.code === "KeyF") {
      e.preventDefault();
      const w = getCurrentWindow();
      await w.setFullscreen(!(await w.isFullscreen())).catch(() => {});
    } else if (!e.ctrlKey && !e.shiftKey && /^Digit[1-9]$/.test(e.code)) {
      const n = Number(e.code.slice(5));
      const t = n === 9 ? terms.tabs.at(-1) : terms.tabs[n - 1];
      if (t) { e.preventDefault(); selectTab(t.id); }
    }
  }

  /** A folder (Finder's "New neoDEX Tab Here", `neodex dir`), or a script or ssh:// link to
   *  run: a new tab for it. */
  type OpenRequest = { kind: "dir"; path: string } | { kind: "run"; cwd: string; command: string };
  function openRequest(r: OpenRequest) {
    if (r.kind === "dir") newTab(r.path);
    else newTab(r.cwd, r.command);
  }

  /** Ask macOS to open shell scripts and ssh:// links with neoDEX. */
  async function makeDefault() {
    const ok = await confirm({
      title: "Make neoDEX the default terminal?",
      detail: "Shell scripts (.command, .sh) and ssh:// links will open in neoDEX. macOS may ask you to confirm.",
      ok: "Make Default",
    });
    if (!ok) return;
    const msg = await invoke<string>("make_default_terminal").catch((e) => `Couldn't change it: ${e}`);
    settings.notice = msg;
  }

  // ── Dragging tabs: along the strip to reorder, out of the window for a window of its own ──
  let dragTab = $state<{ id: number; x: number; y: number; moved: boolean } | null>(null);
  let justDragged = false;
  function dragStart(e: PointerEvent, id: number) {
    if (e.button !== 0 || renaming === id || (e.target as HTMLElement).closest(".x")) return;
    dragTab = { id, x: e.clientX, y: e.clientY, moved: false };
    const el = e.currentTarget as HTMLElement;
    try { el.setPointerCapture(e.pointerId); } catch { /* no such pointer (synthetic event) */ }
    const move = (ev: PointerEvent) => {
      if (!dragTab) return;
      if (!dragTab.moved && Math.hypot(ev.clientX - dragTab.x, ev.clientY - dragTab.y) < 6) return;
      dragTab.moved = true;
      // Over another tab in the strip: take its place.
      const over = [...document.querySelectorAll<HTMLElement>(".tabs .tab.term")].findIndex((t) => {
        const r = t.getBoundingClientRect();
        return ev.clientX >= r.left && ev.clientX < r.right && Math.abs(ev.clientY - (r.top + r.height / 2)) < r.height * 2;
      });
      const from = terms.tabs.findIndex((t) => t.id === dragTab!.id);
      if (over >= 0 && over !== from) moveTab(from, over);
    };
    const up = (ev: PointerEvent) => {
      el.removeEventListener("pointermove", move);
      el.removeEventListener("pointerup", up);
      el.removeEventListener("pointercancel", up);
      const d = dragTab;
      dragTab = null;
      if (!d?.moved) return;
      justDragged = true;
      // Let go outside the window: the tab gets a window of its own, there.
      const outside = ev.clientX < 0 || ev.clientY < 0 || ev.clientX > innerWidth || ev.clientY > innerHeight;
      if (outside && ev.type === "pointerup") moveTabToNewWindow(d.id, { x: ev.screenX - 120, y: ev.screenY - 16 });
    };
    el.addEventListener("pointermove", move);
    el.addEventListener("pointerup", up);
    el.addEventListener("pointercancel", up);
  }
  /** The click that ends a drag doesn't also select or rename. */
  function dragClick(e: MouseEvent) {
    if (justDragged) { e.stopPropagation(); e.preventDefault(); justDragged = false; }
  }

  function startRename(id: number) {
    renaming = id;
    queueMicrotask(() => (document.querySelector(".tab input") as HTMLInputElement | null)?.select());
  }
  function finishRename(e: Event) {
    const t = terms.tabs.find((x) => x.id === renaming);
    if (t) t.name = (e.currentTarget as HTMLInputElement).value.trim();
    renaming = null;
  }
  const badgeLabel = { attention: "needs attention", done: "finished", running: "running", unread: "new output" } as const;
</script>

<svelte:window onkeydown={onKey} />

<header data-tauri-drag-region>
  <span class="brand" data-tauri-drag-region>
    <img src={logo} alt="" data-tauri-drag-region />neo<b data-tauri-drag-region>DEX</b>
  </span>
  <span class="cwd" data-tauri-drag-region>{session.cwd}</span>
  {#if settings.state?.error || settings.notice}
    <span class="notice" role="status">
      {settings.notice || `config.toml: ${settings.state?.error} (using defaults)`}
      {#if settings.notice}<button onclick={() => (settings.notice = "")} aria-label="Dismiss">×</button>{/if}
    </span>
  {/if}
  <button class="mode" class:on={ui.terminalOnly} aria-pressed={ui.terminalOnly} onclick={toggleTerminalOnly}
    title="{ui.terminalOnly ? 'Show' : 'Hide'} the panels (⌘B)">{ui.terminalOnly ? "SHOW PANELS" : "TERMINAL ONLY"}</button>
  <label class="theme">
    THEME
    <select value={ui.theme.id} onchange={(e) => setTheme(e.currentTarget.value).then((err) => (settings.notice = err))}>
      {#if !THEMES.some((t) => t.id === ui.theme.id)}
        <optgroup label="From a theme file"><option value={ui.theme.id}>{ui.theme.name}</option></optgroup>
      {/if}
      {#each THEME_GROUPS as g (g.id)}
        <optgroup label={g.label}>
          {#each THEMES.filter((t) => t.group === g.id) as t (t.id)}<option value={t.id}>{t.name}</option>{/each}
        </optgroup>
      {/each}
    </select>
  </label>
</header>

<main class:solo={ui.terminalOnly}>
  {#if !ui.terminalOnly}<aside class="left"><SystemPanel /></aside>{/if}
  <div class="center">
    <section class="terminal" data-path-drop>
      <div class="tabs">
        {#each terms.tabs as t, i (t.id)}
          {@const st = tabState(t)}
          {@const notes = tabNotes(t)}
          {@const color = leaves(t.layout).map((id) => terms.panes[id]?.tabColor).find(Boolean)}
          <!-- Dragging is a pointer shortcut; the menu and palette move tabs from the keyboard. -->
          <!-- svelte-ignore a11y_no_static_element_interactions -->
          <span class="tab term" class:active={ui.tab === TERMINAL_TAB && terms.active === t.id}
            class:dragging={dragTab?.id === t.id && dragTab.moved} class:colored={!!color} style:--tab-color={color}
            onpointerdown={(e) => dragStart(e, t.id)} onclickcapture={dragClick}
            title={[`${tabTitle(t)}${i < 9 ? ` · ⌘${i + 1}` : ""}`, st && badgeLabel[st], ...notes].filter(Boolean).join("\n")}>
            {#if st}<span class="state {st}" aria-label={badgeLabel[st]}></span>{/if}
            {#if renaming === t.id}
              <!-- svelte-ignore a11y_autofocus -->
              <input value={t.name || tabTitle(t)} autofocus onblur={finishRename}
                onkeydown={(e) => { if (e.key === "Enter") (e.currentTarget as HTMLInputElement).blur(); if (e.key === "Escape") renaming = null; }} aria-label="Tab name" />
            {:else}
              <button onclick={() => selectTab(t.id)} ondblclick={() => startRename(t.id)}>{tabTitle(t)}</button>
            {/if}
            {#if terms.tabs.length > 1}
              <button class="x" onclick={() => closeTab(t.id)}
                aria-label="Close tab {tabTitle(t)}" title="Close tab"><Icon name="close" size={10} /></button>
            {/if}
          </span>
        {/each}
        <button class="tab add" onclick={() => newTab()} aria-label="New tab" title="New tab (⌘T)">+</button>
        <button class="tab" class:active={ui.tab === TASKS_TAB} onclick={() => (ui.tab = TASKS_TAB)}
          title={overdue ? `${overdue} overdue` : "Tasks"}>TASKS{#if overdue}<span class="badge">{overdue}</span>{/if}</button>
        {#each tabs.files as f (f)}
          <span class="tab file" class:active={ui.tab === f}>
            <button onclick={() => (ui.tab = f)} title={tabs.dirty.includes(f) ? `${f} (unsaved)` : f}>{f.split("/").pop()}</button>
            {#if tabs.dirty.includes(f)}<span class="unsaved" aria-label="unsaved"></span>{/if}
            <button class="x" onclick={() => requestClose(f)} aria-label="Close {f}" title="Close"><Icon name="close" size={10} /></button>
          </span>
        {/each}
      </div>
      <!-- Everything stays mounted; only the active tab is shown, so shells keep running. -->
      <div class="term-body" class:hidden={ui.tab !== TERMINAL_TAB}>
        <TermArea visible={ui.tab === TERMINAL_TAB} />
        {#if dropping}<div class="drop">Drop to insert path</div>{/if}
      </div>
      <div class="term-body" class:hidden={ui.tab !== TASKS_TAB}><TasksView active={ui.tab === TASKS_TAB} /></div>
      {#each tabs.files as f (f)}
        <div class="term-body" class:hidden={ui.tab !== f}><FileViewer path={f} active={ui.tab === f} /></div>
      {/each}
    </section>
    {#if !ui.terminalOnly}<div class="bottom"><FilesPanel /></div>{/if}
  </div>
  {#if !ui.terminalOnly}<aside class="right">
    {#if isShown("network")}<NetworkPanel />{/if}
    {#if isShown("commands")}<CommandsPanel />{/if}
    {#if isShown("tasks")}<TaskPanel />{/if}
    {#if isShown("claude")}<ClaudePanel />{/if}
    {#if isShown("this-mac")}<AboutPanel />{/if}
  </aside>{/if}
</main>

<ApprovalPopup />
<QuitPrompt />
<ConfirmPrompt />
<FolderMenu />
<CommandPalette bind:open={palette} onrename={() => startRename(terms.active)} onaction={menuAction} />

{#if drag.path}
  <div class="drag-ghost" style:left="{drag.x + 12}px" style:top="{drag.y + 8}px">{drag.path.split("/").pop()}</div>
{/if}

<style>
  header {
    height: 30px; display: flex; align-items: center; gap: 16px;
    /* leave room for the macOS traffic lights when windowed */
    padding: 0 12px 0 84px; border-bottom: 1px solid var(--line);
    font: var(--fs-label) var(--label); letter-spacing: .14em; color: var(--muted);
  }
  .brand { display: flex; align-items: center; gap: 1px; font: 300 13px var(--label); letter-spacing: .08em; color: var(--accent-dim); }
  .brand img { width: 20px; height: 20px; margin-right: 8px; border-radius: 5px; }
  .brand b { font-weight: 700; letter-spacing: .16em; color: var(--accent); }
  .cwd { flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; letter-spacing: 0; font: var(--fs-meta) var(--mono); }
  .mode { margin-left: auto; padding: 2px 8px; border: 1px solid var(--line-hi); background: none; cursor: pointer; color: var(--muted); font: var(--fs-label) var(--label); letter-spacing: .14em; }
  .mode:hover, .mode.on { color: var(--accent); border-color: var(--accent); }
  .notice + .mode { margin-left: 0; }
  .theme { display: flex; align-items: center; gap: 6px; }
  .notice {
    margin-left: auto; max-width: 46%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; padding: 2px 8px;
    border: 1px solid var(--warn); color: var(--warn); font: var(--fs-meta) var(--label);
  }
  .notice button { margin-left: 6px; padding: 0; border: 0; background: none; color: inherit; font: inherit; cursor: pointer; }
  select { background: var(--bg); color: var(--text); border: 1px solid var(--line-hi); font: var(--fs-meta) var(--label); letter-spacing: .02em; padding: 2px 4px; cursor: pointer; }
  select:hover { border-color: var(--accent); }
  main { height: calc(100% - 30px); display: grid; grid-template-columns: 330px minmax(0, 1fr) 300px; gap: 10px; padding: 10px; }
  aside { display: flex; flex-direction: column; gap: 10px; min-height: 0; }
  .center { display: grid; grid-template-rows: minmax(0, 1fr) 260px; gap: 10px; min-width: 0; min-height: 0; overflow: hidden; }
  .terminal { display: flex; flex-direction: column; min-width: 0; min-height: 0; overflow: hidden; border: 1px solid var(--line); background: var(--bg); background: color-mix(in srgb, var(--bg) calc(var(--alpha) * 100%), transparent); }
  .tabs { display: flex; border-bottom: 1px solid var(--line); overflow-x: auto; flex-shrink: 0; }
  .tabs button { background: none; border: 0; color: inherit; font: inherit; cursor: pointer; }
  .tab.file button { padding: 0; }
  .tab { display: flex; align-items: center; gap: 8px; padding: 6px 12px; color: var(--muted); border-right: 1px solid var(--line);
    font: var(--fs-label) var(--label); letter-spacing: .14em; white-space: nowrap; }
  .tab.file { letter-spacing: .02em; font-size: var(--fs-meta); }
  .tab:hover { color: var(--text); }
  .tab.active { color: var(--accent); background: var(--accent-faint); box-shadow: inset 0 -2px var(--accent); }
  .tab .x { display: flex; opacity: .55; }
  .badge { padding: 0 5px; border-radius: 7px; background: var(--danger); color: var(--bg); font: var(--fs-label) var(--mono); letter-spacing: 0; font-variant-numeric: tabular-nums; }
  .tab.term { letter-spacing: .02em; font-size: var(--fs-meta); max-width: 220px; touch-action: none; }
  .tab.term.dragging { opacity: .6; cursor: grabbing; }
  /* A profile's tab colour (ssh to production in red, say). */
  .tab.term.colored { box-shadow: inset 0 2px var(--tab-color); }
  .tab.term.colored.active { box-shadow: inset 0 2px var(--tab-color), inset 0 -2px var(--accent); }
  .tab.term > button:not(.x) { padding: 0; overflow: hidden; text-overflow: ellipsis; }
  .tab.term input { width: 120px; padding: 0 4px; background: var(--bg); color: var(--text); border: 1px solid var(--accent); font: inherit; }
  .tab.add { font: var(--fs-value) var(--label); padding: 2px 12px; }
  .state { width: 6px; height: 6px; border-radius: 50%; flex-shrink: 0; }
  .state.attention { background: var(--danger); box-shadow: 0 0 0 2px var(--accent-faint); }
  .state.done { background: var(--ok, var(--accent)); }
  .state.running { border: 1px solid var(--accent); border-top-color: transparent; width: 8px; height: 8px; animation: spin .9s linear infinite; }
  .state.unread { background: var(--muted); }
  @keyframes spin { to { transform: rotate(360deg); } }
  .drop {
    position: absolute; inset: 6px; display: flex; align-items: center; justify-content: center; pointer-events: none;
    border: 1px dashed var(--accent); background: var(--accent-faint); color: var(--accent); font: var(--fs-body) var(--label); letter-spacing: .14em; text-transform: uppercase;
  }
  .unsaved { width: 6px; height: 6px; border-radius: 50%; background: var(--warn); flex-shrink: 0; }
  .tab .x:hover { opacity: 1; color: var(--danger); }
  .term-body.hidden { display: none; } /* must beat .term-body { display: flex } below */
  .drag-ghost { position: fixed; z-index: 60; pointer-events: none; padding: 3px 8px; font: var(--fs-meta) var(--label);
    color: var(--bg); background: var(--accent); box-shadow: 0 2px 12px rgba(0,0,0,.4); }
  .term-body { position: relative; flex: 1; display: flex; flex-direction: column; min-width: 0; min-height: 0; overflow: hidden; }
  .right { overflow-y: auto; }
  /* Panels keep their height; the last one (This Mac) takes what is left. */
  .right > :global(*) { flex-shrink: 0; }
  .bottom { min-width: 0; min-height: 0; overflow: hidden; }
  /* Terminal only (⌘B): the terminal fills the window. */
  main.solo { grid-template-columns: minmax(0, 1fr); padding: 0; }
  main.solo .center { grid-template-rows: minmax(0, 1fr); }
  main.solo .terminal { border: 0; }
  @media (max-width: 1250px) {
    main { grid-template-columns: 300px minmax(0, 1fr); }
    .right { display: none; }
  }
</style>

<script lang="ts">
  import { tick } from "svelte";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { THEMES } from "./themes";
  import { TASKS_TAB, changeDir, openFile, setTheme, toggleTerminalOnly, ui } from "./state.svelte";
  import { commands, loadShellCommands, useCommand } from "./commands.svelte";
  import { PANELS, configPath, isShown, settings, shortcutFor as k, togglePanel } from "./config.svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { appsByUse, frequent, openIn, places } from "./places.svelte";
  import { closeCurrent, cyclePane, focusedPane, newTab, pretty, selectTab, split, tabTitle, terms, toggleZoom, views, reopenClosed, equalize, toggleBroadcast, activeTab, newWindow, moveTabToNewWindow } from "./terms.svelte";

  // ⌘⇧P: every action by name, plus jumping to a tab or a recent folder.
  let { open = $bindable(false), onrename, onaction }: { open: boolean; onrename: () => void; onaction: (id: string) => void } = $props();

  interface Item { label: string; hint?: string; run: () => void }
  let query = $state("");
  let index = $state(0);
  let input = $state<HTMLInputElement>();
  let restoreFocus: HTMLElement | null = null;

  $effect(() => {
    if (open) {
      restoreFocus = document.activeElement as HTMLElement | null;
      query = ""; index = 0;
      loadShellCommands();
      invoke<{ name: string; windows: number; attached: boolean }[]>("tmux_sessions").then((s) => (tmux = s)).catch(() => (tmux = []));
      if (!themeFiles.length) invoke<{ source: string; name: string }[]>("theme_files").then((f) => (themeFiles = f)).catch(() => {});
      tick().then(() => input?.focus());
    }
  });

  /** Running tmux sessions, to attach to in a new tab. */
  let tmux = $state<{ name: string; windows: number; attached: boolean }[]>([]);

  // Ghostty's and your own theme files; listed once you type, as there are hundreds.
  let themeFiles = $state<{ source: string; name: string }[]>([]);
  const runIt = (c: string) => useCommand(c).then((err) => { if (err) settings.notice = err; });
  const pick = (spec: string) => setTheme(spec).then((err) => (settings.notice = err));

  const items = $derived.by((): Item[] => {
    const pane = focusedPane();
    const list: Item[] = [
      { label: "New tab", hint: k("new-tab"), run: () => newTab() },
      { label: "New window", hint: k("new-window"), run: newWindow },
      ...(terms.tabs.length > 1 ? [{ label: "Move tab to new window", hint: k("move-tab-to-window"), run: () => moveTabToNewWindow(terms.active) }] : []),
      { label: "Split right", hint: k("split-right"), run: () => pane && split(pane.id, "row") },
      { label: "Split down", hint: k("split-down"), run: () => pane && split(pane.id, "col") },
      { label: "Close pane or tab", hint: k("close"), run: closeCurrent },
      { label: "Next pane", hint: k("next-pane"), run: () => cyclePane(1) },
      { label: "Previous pane", hint: k("prev-pane"), run: () => cyclePane(-1) },
      { label: "Zoom pane (fill the tab)", hint: k("zoom-pane"), run: toggleZoom },
      { label: "Clear screen and scrollback", hint: k("clear"), run: () => pane && views.get(pane.id)?.clear() },
      { label: "Copy last command output", hint: k("copy-output"), run: () => pane && views.get(pane.id)?.copyLastOutput() },
      { label: "Reopen closed tab", hint: k("reopen"), run: reopenClosed },
      { label: "Equalize panes", hint: k("equalize"), run: equalize },
      { label: activeTab()?.broadcast ? "Stop broadcasting input" : "Broadcast input to all panes in this tab", hint: k("broadcast"), run: toggleBroadcast },
      { label: "Rename tab…", run: onrename },
      { label: "Secure Keyboard Entry (on or off)", hint: k("secure-input"), run: () => invoke("secure_input_toggle").catch(() => {}) },
      { label: "Make neoDEX the default terminal…", run: () => onaction("make-default") },
      { label: "tmux: new session", run: () => newTab(pane?.cwd || null, "tmux new-session") },
      ...tmux.map((t) => ({
        label: `tmux: attach ${t.name}`, hint: `${t.windows} window${t.windows === 1 ? "" : "s"}${t.attached ? ", attached elsewhere" : ""}`,
        run: () => newTab(pane?.cwd || null, `tmux attach-session -t '=${t.name.replaceAll("'", "'\\''")}'`),
      })),
      { label: "Show tasks", run: () => (ui.tab = TASKS_TAB) },
      { label: ui.terminalOnly ? "Show panels" : "Terminal only (hide panels)", hint: "⌘B", run: toggleTerminalOnly },
      { label: "Toggle fullscreen", hint: "⌃⌘F", run: async () => { const w = getCurrentWindow(); await w.setFullscreen(!(await w.isFullscreen())); } },
      ...terms.tabs.map((t, i) => ({ label: `Go to tab ${i + 1}: ${tabTitle(t)}`, hint: i < 9 ? `⌘${i + 1}` : undefined, run: () => selectTab(t.id) })),
      ...THEMES.map((t) => ({ label: `Theme: ${t.name}`, hint: ui.theme.id === t.id ? "current" : undefined, run: () => pick(t.id) })),
      ...(query.trim().length > 1 ? themeFiles.map((f) => {
        const spec = `${f.source}:${f.name}`;
        return { label: `Theme: ${f.source === "ghostty" ? "Ghostty" : "File"} › ${f.name}`, hint: ui.theme.id === spec ? "current" : undefined, run: () => pick(spec) };
      }) : []),
      ...commands.saved.map((c) => ({ label: `Run: ${c}`, hint: "saved", run: () => runIt(c) })),
      ...(query.trim().length > 1 ? [
        ...(commands.shell?.aliases ?? []).map((a) => ({ label: `Run: ${a.name}`, hint: a.value.length > 40 ? a.value.slice(0, 39) + "…" : a.value, run: () => runIt(a.name) })),
        ...(commands.shell?.frequent ?? []).filter((f) => !commands.saved.includes(f.command)).map((f) => ({ label: `Run: ${f.command}`, hint: `used ${f.count}×`, run: () => runIt(f.command) })),
      ] : []),
      { label: "Edit config file", hint: settings.state?.error ? "has an error" : undefined, run: async () => openFile(await configPath()) },
      ...PANELS.map((p) => ({ label: `${isShown(p.id) ? "Hide" : "Show"} ${p.label} panel`, run: () => togglePanel(p.id) })),
      ...(pane?.cwd ? appsByUse().map((a) => ({ label: `Open ${pretty(pane.cwd)} in ${a.name}`, run: () => openIn(a, pane.cwd) })) : []),
      ...[...new Set([...places.pinned, ...frequent(12), ...terms.recent])].flatMap((d) => [
        { label: `cd ${pretty(d)}`, hint: places.pinned.includes(d) ? "pinned" : "in this pane", run: () => changeDir(d) },
        { label: `New tab in ${pretty(d)}`, run: () => newTab(d) },
      ]),
    ];
    return list;
  });

  /** Subsequence match; earlier and tighter matches rank higher. */
  function score(label: string, q: string): number {
    if (!q) return 1;
    const l = label.toLowerCase();
    let at = -1, gaps = 0;
    for (const c of q.toLowerCase()) {
      const i = l.indexOf(c, at + 1);
      if (i < 0) return 0;
      gaps += i - at - 1;
      at = i;
    }
    return 1000 - gaps + (l.startsWith(q.toLowerCase()) ? 500 : 0);
  }

  const shown = $derived(
    items.map((it) => ({ it, s: score(it.label, query.trim()) })).filter((x) => x.s > 0).sort((a, b) => b.s - a.s).slice(0, 12).map((x) => x.it),
  );
  $effect(() => { if (index >= shown.length) index = Math.max(0, shown.length - 1); });

  function close() {
    open = false;
    restoreFocus?.focus();
  }

  function choose(it: Item | undefined) {
    if (!it) return;
    open = false;
    it.run();
  }

  function onKey(e: KeyboardEvent) {
    if (e.key === "Escape") { e.preventDefault(); close(); }
    else if (e.key === "ArrowDown") { e.preventDefault(); index = (index + 1) % Math.max(1, shown.length); }
    else if (e.key === "ArrowUp") { e.preventDefault(); index = (index - 1 + shown.length) % Math.max(1, shown.length); }
    else if (e.key === "Enter") { e.preventDefault(); choose(shown[index]); }
  }
</script>

{#if open}
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="backdrop" onclick={close}>
    <div class="palette" role="dialog" tabindex="-1" aria-label="Command palette" onclick={(e) => e.stopPropagation()}>
      <input bind:this={input} bind:value={query} onkeydown={onKey} oninput={() => (index = 0)}
        placeholder="Type a command, tab, theme or folder" aria-label="Command" />
      <ul role="listbox">
        {#each shown as it, i (it.label)}
          <li role="option" aria-selected={i === index}>
            <button class:on={i === index} onclick={() => choose(it)} onmousemove={() => (index = i)}>
              <span>{it.label}</span>{#if it.hint}<kbd>{it.hint}</kbd>{/if}
            </button>
          </li>
        {:else}
          <li class="none">No matching command.</li>
        {/each}
      </ul>
    </div>
  </div>
{/if}

<style>
  .backdrop { position: fixed; inset: 0; z-index: 55; display: flex; justify-content: center; align-items: flex-start; padding-top: 14vh; background: rgba(0, 0, 0, .35); }
  .palette { width: min(560px, 92vw); background: var(--bg); border: 1px solid var(--line-hi); box-shadow: 0 18px 48px rgba(0, 0, 0, .55); animation: pop .15s var(--ease-out); }
  @keyframes pop { from { transform: translateY(-6px); opacity: 0; } }
  input {
    width: 100%; padding: 10px 12px; border: 0; border-bottom: 1px solid var(--line); background: transparent; color: var(--text);
    font: var(--fs-value) var(--label); -webkit-user-select: text; user-select: text;
  }
  input:focus { outline: none; }
  input::placeholder { color: var(--muted); }
  ul { list-style: none; margin: 0; padding: 4px 0; max-height: 50vh; overflow-y: auto; }
  button {
    width: 100%; display: flex; justify-content: space-between; gap: 12px; padding: 6px 12px; border: 0; background: none; cursor: pointer;
    color: var(--text); font: var(--fs-body) var(--label); text-align: left;
  }
  button span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  button.on { background: var(--accent-faint); color: var(--accent); }
  kbd { font: var(--fs-meta) var(--mono); color: var(--muted); white-space: nowrap; }
  .none { padding: 8px 12px; color: var(--muted); font: var(--fs-body) var(--label); }
</style>

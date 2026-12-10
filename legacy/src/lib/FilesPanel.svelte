<script lang="ts">
  import { invoke } from "@tauri-apps/api/core";
  import { changeDir, drag, insertPaths, openFile, session } from "./state.svelte";
  import { bytes } from "./format";
  import Icon from "./Icon.svelte";
  import { frequent, isPinned, openFolderMenu, places, togglePin } from "./places.svelte";

  interface Entry { name: string; path: string; isDir: boolean; isSymlink: boolean; hidden: boolean; size: number; modified: number | null }
  interface Listing { path: string; parent: string | null; entries: Entry[]; mount: string | null; mountUsedPct: number | null }

  const MAX_SHOWN = 400;
  let listing = $state<Listing | null>(null);
  let error = $state("");
  let showHidden = $state(false);
  let view = $state<"grid" | "list">("grid");
  let notice = $state("");
  let noticeTimer: ReturnType<typeof setTimeout> | undefined;
  let requestSeq = 0;

  // Reload whenever the shell changes directory or a command finishes. Only the newest
  // request may land: after a quick `cd a; cd b` a slow listing of `a` must not win.
  $effect(() => {
    const path = session.cwd;
    session.tick;
    if (!path) return;
    const seq = ++requestSeq;
    invoke<Listing>("list_dir", { path })
      .then((l) => { if (seq === requestSeq) { listing = l; error = ""; } })
      .catch((e) => { if (seq === requestSeq) error = String(e); });
  });

  const shown = $derived((listing?.entries ?? []).filter((e) => showHidden || !e.hidden));
  const home = $derived(session.cwd.match(/^\/Users\/[^/]+/)?.[0] ?? "");
  const frequentDirs = $derived(frequent(6, home));
  const base = (p: string) => p.replace(/\/+$/, "").split("/").pop() || "/";
  const prettyPath = $derived(home && session.cwd.startsWith(home) ? "~" + session.cwd.slice(home.length) : session.cwd);

  function activate(e: Entry) {
    if (justDragged) return;
    if (e.isDir) cd(e.path);
    else openFile(e.path);
  }

  async function cd(path: string) {
    if (await changeDir(path)) return;
    notice = "Terminal is busy; finish or quit the running program first.";
    clearTimeout(noticeTimer);
    noticeTimer = setTimeout(() => (notice = ""), 3000);
  }

  // Drag an entry onto the terminal to type its path (pointer-based; see state.svelte.ts).
  const DRAG_THRESHOLD = 6;
  let pressed: { path: string; x: number; y: number } | null = null;
  let justDragged = false;

  function press(ev: PointerEvent, path: string) {
    if (ev.button === 0) pressed = { path, x: ev.clientX, y: ev.clientY };
  }
  function move(ev: PointerEvent) {
    if (!pressed) return;
    if (!drag.path && Math.hypot(ev.clientX - pressed.x, ev.clientY - pressed.y) > DRAG_THRESHOLD) drag.path = pressed.path;
    if (drag.path) { drag.x = ev.clientX; drag.y = ev.clientY; }
  }
  function release(ev: PointerEvent) {
    if (drag.path) {
      const target = document.elementFromPoint(ev.clientX, ev.clientY)?.closest("[data-path-drop]");
      if (target) insertPaths([drag.path]);
      justDragged = true;
      setTimeout(() => (justDragged = false));
    }
    drag.path = null;
    pressed = null;
  }
  function cancelDrag() {
    drag.path = null;
    pressed = null;
  }
  function goUp() {
    if (listing?.parent) cd(listing.parent);
  }
  function kind(e: Entry): string {
    if (e.isDir) return e.isSymlink ? "Folder link" : "Folder";
    const ext = e.name.includes(".") && !e.name.startsWith(".") ? e.name.split(".").pop()!.toUpperCase() : "";
    return (e.isSymlink ? "Link " : "") + (ext ? `${ext} file` : "File");
  }
  const date = (ms: number | null) => (ms ? new Date(ms).toLocaleString([], { dateStyle: "short", timeStyle: "short" }) : "--");
</script>

{#snippet place(d: string)}
  <div class="place" class:here={d === session.cwd} oncontextmenu={(e) => openFolderMenu(d, e)} role="listitem">
    <button class="go" onclick={() => cd(d)} title="{d}: go here">{base(d)}</button>
    <button class="more" onclick={(e) => openFolderMenu(d, e)} aria-label="More for {base(d)}" title="Open in an app, new tab, pin…"><Icon name="more" size={12} /></button>
  </div>
{/snippet}

<svelte:window onpointermove={move} onpointerup={release} onpointercancel={cancelDrag} onblur={cancelDrag} />

<section class="panel files">
  <div class="title">
    Filesystem
    <span class="tools">
      <button onclick={() => (showHidden = !showHidden)}>{showHidden ? "Hide dotfiles" : "Show dotfiles"}</button>
      <button class:on={view === "grid"} onclick={() => (view = "grid")} aria-label="Grid view" aria-pressed={view === "grid"} title="Grid view"><Icon name="grid" size={12} /></button>
      <button class:on={view === "list"} onclick={() => (view = "list")} aria-label="List view" aria-pressed={view === "list"} title="List view"><Icon name="list" size={12} /></button>
      <button onclick={() => togglePin(session.cwd)} aria-pressed={isPinned(session.cwd)} class:on={isPinned(session.cwd)}
        title={isPinned(session.cwd) ? "Unpin this folder" : "Pin this folder to Places"}><Icon name="pin" size={12} />{isPinned(session.cwd) ? "Pinned" : "Pin"}</button>
      <button onclick={(e) => openFolderMenu(session.cwd, e)} title="Open this folder in an app, a new tab…"><Icon name="external" size={12} />Open in…</button>
      <b>{prettyPath}</b>
    </span>
  </div>

  <div class="split">
  <nav class="places" aria-label="Places">
    <small>Pinned</small>
    {#each places.pinned as d (d)}
      {@render place(d)}
    {:else}
      <p class="hint">Pin folders with the pin button or a folder's right-click menu.</p>
    {/each}
    <small>Frequent</small>
    {#each frequentDirs as d (d)}
      {@render place(d)}
    {:else}
      <p class="hint">Folders you visit often show up here.</p>
    {/each}
  </nav>

  <div class="body">
    {#if error}
      <p class="err">Can't list this folder: {error}. <code>cd</code> somewhere else in the terminal to load another folder.</p>
    {:else if view === "grid"}
      <div class="grid">
        {#if listing?.parent}
          <button class="item" onclick={goUp} title="Go up">
            <svg viewBox="0 0 32 32"><path d="M4 9h9l3 3h12v15H4z" /><path d="M16 23v-8m-4 4 4-4 4 4" class="stroke" /></svg>
            <span>Go up</span>
          </button>
        {/if}
        {#each shown.slice(0, MAX_SHOWN) as e (e.path)}
          <button class="item" class:dim={e.hidden} onclick={() => activate(e)} onpointerdown={(ev) => press(ev, e.path)} title={e.path}
            oncontextmenu={(ev) => e.isDir && openFolderMenu(e.path, ev)}>
            {#if e.isDir}
              <svg viewBox="0 0 32 32"><path d="M4 9h9l3 3h12v15H4z" /></svg>
            {:else if e.isSymlink}
              <svg viewBox="0 0 32 32"><path d="M13 19l6-6m-8 2-3 3a4 4 0 0 0 6 6l3-3m2-6 3-3a4 4 0 0 0-6-6l-3 3" class="stroke" /></svg>
            {:else}
              <svg viewBox="0 0 32 32"><path d="M8 4h11l6 6v18H8z" /><path d="M19 4v6h6" class="cut" /></svg>
            {/if}
            <span class:link={e.isSymlink}>{e.name}</span>
          </button>
        {/each}
      </div>
    {:else}
      <table>
        <tbody>
          {#if listing?.parent}
            <tr onclick={goUp}><td class="n"><Icon name="up" size={12} /> Go up</td><td></td><td></td><td></td></tr>
          {/if}
          {#each shown.slice(0, MAX_SHOWN) as e (e.path)}
            <tr class:dim={e.hidden} onclick={() => activate(e)} onpointerdown={(ev) => press(ev, e.path)}
              oncontextmenu={(ev) => e.isDir && openFolderMenu(e.path, ev)}>
              <td class="n"><Icon name={e.isDir ? "folder" : "file"} size={12} /> {e.name}</td><td>{kind(e)}</td><td>{e.isDir ? "" : bytes(e.size)}</td><td>{date(e.modified)}</td>
            </tr>
          {/each}
        </tbody>
      </table>
    {/if}
    {#if listing && !error && shown.length === 0}
      <p class="more">{listing.entries.length ? "Only dotfiles here. Use Show dotfiles above to list them." : "This folder is empty."}</p>
    {/if}
    {#if notice}<p class="more">{notice}</p>{/if}
    {#if shown.length > MAX_SHOWN}<p class="more">+{shown.length - MAX_SHOWN} more not shown</p>{/if}
  </div>
  </div>

  <div class="mount">
    <span class="disk"><span>Disk <b>{listing?.mount ?? "--"}</b></span><span><b>{listing?.mountUsedPct?.toFixed(0) ?? "--"}%</b> used</span></span>
    <div class="bar"><div style:width="{listing?.mountUsedPct ?? 0}%"></div></div>
  </div>
</section>

<style>
  .files { display: flex; flex-direction: column; min-height: 0; min-width: 0; height: 100%; }
  .tools { display: flex; align-items: center; gap: 10px; min-width: 0; }
  .tools button { display: flex; align-items: center; background: none; border: 0; color: var(--muted); font: var(--fs-label) var(--label); letter-spacing: .02em; text-transform: none; cursor: pointer; padding: 0; }
  .tools button:hover { color: var(--text); }
  .tools button.on { color: var(--accent); }
  .tools button { gap: 4px; }
  .split { flex: 1; min-height: 0; display: grid; grid-template-columns: 168px minmax(0, 1fr); gap: 12px; }
  .places { min-height: 0; overflow-y: auto; border-right: 1px solid var(--line); padding-right: 8px; }
  .places small { display: block; margin: 2px 0 4px; font: var(--fs-label) var(--label); letter-spacing: .14em; text-transform: uppercase; color: var(--muted); }
  .places small:not(:first-child) { margin-top: 10px; }
  .hint { margin: 0 0 4px; color: var(--muted); font: var(--fs-meta)/1.4 var(--label); }
  .place { display: flex; align-items: center; }
  .place:hover { background: var(--accent-faint); }
  .place.here .go { color: var(--accent); }
  .place button { background: none; border: 0; cursor: pointer; color: var(--text); }
  .go { flex: 1; min-width: 0; text-align: left; padding: 3px 4px; font: var(--fs-body) var(--label); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .more { display: flex; padding: 3px 4px; color: var(--muted) !important; opacity: 0; }
  .place:hover .more, .more:focus-visible { opacity: 1; }
  .more:hover { color: var(--accent) !important; }
  .body { flex: 1; min-height: 0; overflow-y: auto; }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(88px, 1fr)); gap: 4px 6px; }
  .item { background: none; border: 1px solid transparent; color: var(--text); font: var(--fs-meta) var(--label); padding: 6px 4px; cursor: pointer; min-width: 0; }
  .item:hover { border-color: var(--line-hi); background: var(--accent-faint); }
  .item svg { width: 32px; height: 32px; display: block; margin: 0 auto 4px; fill: var(--accent-dim); }
  .item svg .stroke { fill: none; stroke: var(--bg); stroke-width: 2.2; stroke-linecap: round; }
  .item svg .cut { fill: var(--accent); }
  .item svg:has(.stroke:only-child) path { fill: none; stroke: var(--accent-dim); }
  .item span { display: block; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .item span.link { text-decoration: underline; }
  .dim { opacity: .55; }
  table { width: 100%; border-collapse: collapse; font: var(--fs-body) var(--label); }
  tr { cursor: pointer; }
  tr:hover { background: var(--accent-faint); }
  td { padding: 3px 6px; white-space: nowrap; color: var(--muted); }
  td.n { color: var(--text); width: 45%; max-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  td.n :global(.icon) { color: var(--accent-dim); margin-right: 4px; }
  td:nth-child(3) { text-align: right; font-variant-numeric: tabular-nums; }
  td:nth-child(4) { text-align: right; font-variant-numeric: tabular-nums; }
  .err, .more { color: var(--muted); font: var(--fs-meta) var(--label); margin: 8px 4px; }
  .err { color: var(--warn); }
  .err code { font: var(--fs-meta) var(--mono); color: var(--text); }
  .mount { display: grid; grid-template-columns: auto 1fr; align-items: center; gap: 12px; padding-top: 8px; font: var(--fs-meta) var(--label); color: var(--muted); font-variant-numeric: tabular-nums; }
  .mount b { color: var(--text); font-weight: 500; }
  .disk { display: flex; gap: 12px; }
  .mount .bar { height: 6px; }
</style>

<script lang="ts">
  import { tick } from "svelte";
  import { changeDir } from "./state.svelte";
  import { newTab } from "./terms.svelte";
  import { appsByUse, folderMenu, isPinned, openIn, togglePin } from "./places.svelte";
  import Icon from "./Icon.svelte";

  // What you can do with a folder: go there, open a tab there, pin it, or open it in an app.
  let menu = $state<HTMLDivElement>();
  let error = $state("");
  let pos = $state({ x: 0, y: 0 });

  const dir = $derived(folderMenu.dir);
  const name = $derived(dir ? dir.replace(/\/+$/, "").split("/").pop() || "/" : "");

  $effect(() => {
    if (!dir) return;
    error = "";
    pos = { x: folderMenu.x, y: folderMenu.y };
    tick().then(() => {
      if (!menu) return;
      // Keep it on screen.
      const r = menu.getBoundingClientRect();
      pos = { x: Math.min(pos.x, innerWidth - r.width - 8), y: pos.y + r.height > innerHeight - 8 ? Math.max(8, pos.y - r.height) : pos.y };
      menu.querySelector("button")?.focus();
    });
  });

  const close = () => (folderMenu.dir = null);

  async function act(f: () => Promise<string | boolean | void> | string | boolean | void) {
    const r = await f();
    if (typeof r === "string" && r) error = r;
    else if (r === false) error = "The terminal is busy. Quit the running program first, or open a new tab here.";
    else close();
  }

  function onKey(e: KeyboardEvent) {
    if (!dir) return;
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); return; }
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    e.preventDefault();
    const items = [...(menu?.querySelectorAll("button") ?? [])];
    const i = items.indexOf(document.activeElement as HTMLButtonElement);
    items[(i + (e.key === "ArrowDown" ? 1 : -1) + items.length) % items.length]?.focus();
  }
</script>

<svelte:window onkeydowncapture={onKey} />

{#if dir}
  <!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
  <div class="catcher" onclick={close} oncontextmenu={(e) => { e.preventDefault(); close(); }}></div>
  <div class="menu" role="menu" aria-label="{name} folder" bind:this={menu} style:left="{pos.x}px" style:top="{pos.y}px">
    <div class="head" title={dir}>{name}</div>
    <button role="menuitem" onclick={() => act(() => changeDir(dir))}>Go here in the terminal</button>
    <button role="menuitem" onclick={() => act(() => { newTab(dir); })}>New tab here</button>
    <button role="menuitem" onclick={() => act(() => { togglePin(dir); })}><Icon name="pin" size={12} />{isPinned(dir) ? "Unpin" : "Pin to Places"}</button>
    <button role="menuitem" onclick={() => act(() => navigator.clipboard.writeText(dir).then(() => ""))}>Copy path</button>
    {#if appsByUse().length}
      <div class="sep"></div>
      {#each appsByUse() as app (app.path)}
        <button role="menuitem" onclick={() => act(() => openIn(app, dir))}><Icon name="external" size={12} />Open in {app.name}</button>
      {/each}
    {/if}
    {#if error}<p class="err">{error}</p>{/if}
  </div>
{/if}

<style>
  .catcher { position: fixed; inset: 0; z-index: 56; }
  .menu {
    position: fixed; z-index: 57; min-width: 200px; max-width: 320px; max-height: 70vh; overflow-y: auto; padding: 4px 0;
    background: var(--bg); border: 1px solid var(--line-hi); box-shadow: 0 12px 32px rgba(0, 0, 0, .5);
  }
  .head { padding: 4px 12px 6px; font: var(--fs-label) var(--label); letter-spacing: .14em; text-transform: uppercase; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  button {
    width: 100%; display: flex; align-items: center; gap: 8px; padding: 5px 12px; border: 0; background: none; cursor: pointer;
    color: var(--text); font: var(--fs-body) var(--label); text-align: left; white-space: nowrap;
  }
  button :global(.icon) { color: var(--muted); }
  button:hover, button:focus-visible { background: var(--accent-faint); color: var(--accent); outline: none; }
  button:not(:has(.icon)) { padding-left: 32px; }
  .sep { height: 1px; margin: 4px 0; background: var(--line); }
  .err { margin: 4px 12px; max-width: 280px; white-space: normal; color: var(--danger); font: var(--fs-meta) var(--label); }
</style>

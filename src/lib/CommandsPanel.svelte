<script lang="ts">
  import { onMount } from "svelte";
  import { commands, loadShellCommands, removeCommand, saveCommand, useCommand } from "./commands.svelte";
  import { settings } from "./config.svelte";

  // Saved commands, aliases and most used commands. Click runs one in the focused pane;
  // ⌥-click only types it there. ☆ saves a command, ★ removes it from SAVED.
  type View = "saved" | "aliases" | "frequent";
  let view = $state<View>(commands.saved.length ? "saved" : "frequent");
  let filter = $state("");
  let adding = $state("");

  onMount(() => { loadShellCommands(); });

  interface Row { key: string; label: string; detail?: string; command: string }
  const rows = $derived.by((): Row[] => {
    const q = filter.trim().toLowerCase();
    const all: Row[] =
      view === "saved" ? commands.saved.map((c) => ({ key: c, label: c, command: c }))
      : view === "aliases" ? (commands.shell?.aliases ?? []).map((a) => ({ key: a.name, label: a.name, detail: a.value, command: a.name }))
      : (commands.shell?.frequent ?? []).map((f) => ({ key: f.command, label: f.command, detail: `×${f.count}`, command: f.command }));
    return q ? all.filter((r) => r.label.toLowerCase().includes(q) || r.detail?.toLowerCase().includes(q)) : all;
  });

  async function use(r: Row, e: MouseEvent) {
    const err = await useCommand(r.command, e.altKey);
    if (err) settings.notice = err;
  }

  const counts = $derived({ saved: commands.saved.length, aliases: commands.shell?.aliases.length ?? 0, frequent: commands.shell?.frequent.length ?? 0 });
</script>

<section class="panel commands">
  <div class="title">
    Commands
    <button class="refresh" onclick={() => loadShellCommands(true)} disabled={commands.loading}
      title="Read aliases and history again">{commands.loading ? "reading…" : commands.shell?.shell ?? ""}</button>
  </div>
  <div class="views" role="tablist">
    {#each [["saved", "Saved"], ["aliases", "Aliases"], ["frequent", "Most used"]] as [id, label] (id)}
      <button role="tab" aria-selected={view === id} class:on={view === id} onclick={() => (view = id as View)}>
        {label}<span>{counts[id as View]}</span>
      </button>
    {/each}
  </div>
  {#if view === "saved"}
    <form onsubmit={(e) => { e.preventDefault(); saveCommand(adding); adding = ""; }}>
      <input bind:value={adding} placeholder="Save a command…" aria-label="New saved command" spellcheck="false" />
    </form>
  {:else}
    <input bind:value={filter} placeholder="Filter" aria-label="Filter {view}" spellcheck="false" />
  {/if}
  <ul>
    {#each rows as r (r.key)}
      <li>
        <button class="cmd" onclick={(e) => use(r, e)} title="Run {r.command} · ⌥-click to type it without running">
          <span class="label">{r.label}</span>{#if r.detail}<span class="detail">{r.detail}</span>{/if}
        </button>
        {#if view === "saved"}
          <button class="star on" onclick={() => removeCommand(r.command)} aria-label="Remove {r.command}" title="Remove">★</button>
        {:else}
          {@const saved = commands.saved.includes(r.command)}
          <button class="star" class:on={saved} onclick={() => (saved ? removeCommand(r.command) : saveCommand(r.command))}
            aria-label="{saved ? 'Remove' : 'Save'} {r.command}" title={saved ? "Remove from Saved" : "Save"}>{saved ? "★" : "☆"}</button>
        {/if}
      </li>
    {:else}
      <li class="none">
        {#if view === "saved"}Save commands here, or ☆ one under Aliases or Most used.
        {:else if commands.loading}Reading your shell…
        {:else if commands.error}Couldn't read your shell: {commands.error}
        {:else if filter}No matches.
        {:else}None found.{/if}
      </li>
    {/each}
  </ul>
</section>

<style>
  .commands { display: flex; flex-direction: column; min-height: 0; }
  .refresh { padding: 0; border: 0; background: none; cursor: pointer; font: var(--fs-meta) var(--label); letter-spacing: .02em; text-transform: none; color: var(--muted); }
  .refresh:hover:not(:disabled) { color: var(--accent); }
  .views { display: flex; gap: 2px; margin-bottom: 6px; }
  .views button {
    flex: 1; display: flex; justify-content: center; gap: 5px; padding: 3px 0; cursor: pointer;
    border: 1px solid var(--line); background: none; color: var(--muted); font: var(--fs-label) var(--label); letter-spacing: .1em; text-transform: uppercase;
  }
  .views button span { font-family: var(--mono); letter-spacing: 0; opacity: .8; font-variant-numeric: tabular-nums; }
  .views button:hover { color: var(--text); }
  .views button.on { color: var(--accent); border-color: var(--accent); background: var(--accent-faint); }
  input {
    width: 100%; background: var(--bg); color: var(--text); border: 1px solid var(--line-hi); padding: 4px 6px;
    font: var(--fs-body) var(--mono); -webkit-user-select: text; user-select: text;
  }
  input:focus { border-color: var(--accent); outline: none; }
  input::placeholder { color: var(--muted); font-family: var(--label); }
  ul { list-style: none; margin: 6px 0 0; padding: 0; max-height: 196px; overflow-y: auto; }
  li { display: flex; align-items: center; gap: 4px; min-height: 24px; border-bottom: 1px solid var(--line); }
  li.none { color: var(--muted); border: 0; font: var(--fs-body) var(--label); padding-top: 4px; }
  .cmd {
    flex: 1; min-width: 0; display: flex; align-items: baseline; gap: 8px; padding: 4px 0; border: 0; background: none; cursor: pointer;
    text-align: left; font: var(--fs-body) var(--mono); color: var(--text);
  }
  .label { flex-shrink: 0; max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .detail { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--muted); font-size: var(--fs-meta); }
  .cmd:hover .label { color: var(--accent); }
  .star { padding: 0 2px; border: 0; background: none; cursor: pointer; color: var(--muted); font: var(--fs-body) var(--label); opacity: .6; }
  .star.on { color: var(--warn); opacity: 1; }
  .star:hover { opacity: 1; color: var(--accent); }
</style>

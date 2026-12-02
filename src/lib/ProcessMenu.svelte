<script lang="ts">
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";

  // What you can do with a process: quit it, force quit it (after a second, explicit
  // confirmation), or copy its PID. Opened from the Top processes table.
  interface Target { pid: number; name: string; user?: string | null }
  let { proc, at, onclose, ondone }: {
    proc: Target;
    at: { x: number; y: number };
    onclose: () => void;
    /** Finished an action; `msg` says what happened, `gone` that the process is certainly ended. */
    ondone: (msg: string, gone?: boolean) => void;
  } = $props();

  let menu = $state<HTMLDivElement>();
  let pos = $state({ x: 0, y: 0 });
  let confirming = $state(false);
  let busy = $state(false);
  let error = $state("");

  onMount(async () => {
    pos = { ...at };
    await tick();
    if (!menu) return;
    // Keep it on screen.
    const r = menu.getBoundingClientRect();
    pos = { x: Math.max(8, Math.min(pos.x, innerWidth - r.width - 8)), y: pos.y + r.height > innerHeight - 8 ? Math.max(8, pos.y - r.height) : pos.y };
    menu.querySelector("button")?.focus();
  });

  async function signal(force: boolean) {
    if (force && !confirming) { confirming = true; error = ""; return; }
    busy = true;
    error = "";
    try {
      await invoke("kill_process", { pid: proc.pid, force });
      // SIGKILL can't be ignored; SIGTERM lets the process decide, so it stays listed until it exits.
      ondone(force ? `Force quit ${proc.name} (${proc.pid})` : `Asked ${proc.name} (${proc.pid}) to quit`, force);
    } catch (e) {
      error = String(e);
      confirming = false;
    } finally {
      busy = false;
    }
  }

  async function copyPid() {
    try { await navigator.clipboard.writeText(String(proc.pid)); ondone(`Copied PID ${proc.pid}`); }
    catch { error = "Couldn't copy to the clipboard"; }
  }

  function onKey(e: KeyboardEvent) {
    if (e.key === "Escape") {
      e.preventDefault(); e.stopPropagation();
      if (confirming) confirming = false; else onclose();
      return;
    }
    if (e.key === "Tab") { e.preventDefault(); onclose(); return; }
    if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
    e.preventDefault();
    const items = [...(menu?.querySelectorAll("button") ?? [])];
    const i = items.indexOf(document.activeElement as HTMLButtonElement);
    items[(i + (e.key === "ArrowDown" ? 1 : -1) + items.length) % items.length]?.focus();
  }
</script>

<svelte:window onkeydowncapture={onKey} />

<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_static_element_interactions -->
<div class="catcher" onclick={onclose} oncontextmenu={(e) => { e.preventDefault(); onclose(); }}></div>
<div class="menu" role="menu" aria-label="{proc.name}, process {proc.pid}" bind:this={menu} style:left="{pos.x}px" style:top="{pos.y}px">
  <div class="head" title={proc.name}>{proc.name}</div>
  <div class="sub">PID {proc.pid}{proc.user ? ` · ${proc.user}` : ""}</div>
  <button role="menuitem" disabled={busy} onclick={() => { confirming = false; signal(false); }}>Quit<small>SIGTERM</small></button>
  <button role="menuitem" class="force" class:armed={confirming} disabled={busy} onclick={() => signal(true)}>
    {#if confirming}Click again to force quit<small>SIGKILL</small>{:else}Force Quit…<small>SIGKILL</small>{/if}
  </button>
  {#if confirming}
    <p class="warn" role="alert">Ends {proc.name} immediately, without letting it save. Press again to confirm, Esc to cancel.</p>
  {/if}
  <div class="sep"></div>
  <button role="menuitem" onclick={copyPid}>Copy PID</button>
  {#if error}<p class="err" role="alert">{error}</p>{/if}
</div>

<style>
  .catcher { position: fixed; inset: 0; z-index: 56; }
  .menu {
    position: fixed; z-index: 57; min-width: 210px; max-width: 280px; padding: 4px 0;
    background: var(--bg); border: 1px solid var(--line-hi); box-shadow: 0 12px 32px rgba(0, 0, 0, .5);
  }
  .head { padding: 4px 12px 0; font: var(--fs-label) var(--label); letter-spacing: .14em; text-transform: uppercase; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .sub { padding: 2px 12px 6px; font: var(--fs-meta) var(--mono); color: var(--muted); font-variant-numeric: tabular-nums; }
  button {
    width: 100%; display: flex; align-items: center; justify-content: space-between; gap: 8px; padding: 5px 12px; border: 0; background: none; cursor: pointer;
    color: var(--text); font: var(--fs-body) var(--label); text-align: left; white-space: nowrap;
  }
  button small { font: var(--fs-label) var(--mono); color: var(--muted); letter-spacing: .04em; }
  button:hover, button:focus-visible { background: var(--accent-faint); color: var(--accent); outline: none; }
  button:disabled { opacity: .5; cursor: default; }
  .force.armed, .force.armed:hover, .force.armed:focus-visible { background: var(--danger); color: var(--bg); }
  .force.armed small { color: var(--bg); }
  .sep { height: 1px; margin: 4px 0; background: var(--line); }
  .warn, .err { margin: 4px 12px; white-space: normal; font: var(--fs-meta)/1.4 var(--label); }
  .warn { color: var(--warn); }
  .err { color: var(--danger); }
</style>

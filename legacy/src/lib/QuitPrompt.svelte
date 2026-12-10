<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { quit, savers, tabs, ui } from "./state.svelte";

  // ⌘Q / closing the window while files are unsaved: the core asks here instead of quitting.
  let busy = $state(false);
  let error = $state("");

  onMount(() => {
    const un = listen("quit-requested", () => {
      error = "";
      quit.asking = true;
    });
    return () => { un.then((f) => f()); };
  });

  function cancel() {
    if (busy) return;
    quit.asking = false;
  }

  function discard() {
    if (busy) return;
    invoke("quit_app").catch(() => {});
  }

  async function saveAll() {
    if (busy) return;
    busy = true;
    error = "";
    const failed: string[] = [];
    for (const p of [...tabs.dirty]) {
      const ok = await (savers.get(p)?.() ?? Promise.resolve(false));
      if (!ok) failed.push(p);
    }
    busy = false;
    if (!failed.length) return void invoke("quit_app").catch(() => {});
    ui.tab = failed[0];
    error = `Couldn't save ${failed.map(name).join(", ")}. Fix it in its tab, or quit without saving.`;
  }

  const name = (p: string) => p.split("/").pop() ?? p;
  const dir = (p: string) => p.slice(0, p.lastIndexOf("/")) || "/";

  // Esc cancels, ⌘↩ saves and quits. Keys never reach the terminal while this is open.
  function onKey(e: KeyboardEvent) {
    if (!quit.asking) return;
    const go = e.key === "Enter" && e.metaKey;
    if (e.key !== "Escape" && !go) return;
    e.preventDefault(); e.stopPropagation();
    if (e.repeat) return;
    if (go) saveAll(); else cancel();
  }
</script>

<svelte:window onkeydowncapture={onKey} />

{#if quit.asking}
  <div class="backdrop">
    <div class="popup" role="alertdialog" aria-labelledby="quit-title" aria-describedby="quit-files">
      <div class="head" id="quit-title">
        {tabs.dirty.length === 1 ? "1 file has" : `${tabs.dirty.length} files have`} unsaved changes
      </div>
      <ul id="quit-files">
        {#each tabs.dirty as p (p)}<li title={p}>{name(p)}<span>&lrm;{dir(p)}</span></li>{/each}
      </ul>
      {#if error}<p class="error">{error}</p>{/if}
      <div class="actions">
        <button class="discard" onclick={discard} disabled={busy}>Quit without saving</button>
        <span class="gap"></span>
        <button onclick={cancel} disabled={busy}>Cancel <kbd>esc</kbd></button>
        <button class="save" onclick={saveAll} disabled={busy}>{busy ? "Saving…" : "Save all and quit"} <kbd>⌘↩</kbd></button>
      </div>
    </div>
  </div>
{/if}

<style>
  .backdrop { position: fixed; inset: 0; display: flex; align-items: flex-start; justify-content: center; padding-top: 12vh; background: rgba(0, 0, 0, .45); z-index: 60; }
  .popup {
    width: min(560px, 92vw); border: 1px solid var(--line-hi); background: var(--bg);
    box-shadow: 0 18px 48px rgba(0, 0, 0, .55); padding: 14px 16px;
    animation: pop .18s var(--ease-out);
  }
  @keyframes pop { from { transform: translateY(-6px); opacity: 0; } }
  .head { font: var(--fs-value) var(--label); margin-bottom: 8px; }
  ul { list-style: none; margin: 0 0 12px; padding: 0; max-height: 30vh; overflow: auto; }
  li { display: flex; align-items: baseline; gap: 8px; padding: 4px 0; font: var(--fs-body) var(--mono); color: var(--text); }
  li::before { content: ""; width: 6px; height: 6px; border-radius: 50%; background: var(--warn); flex-shrink: 0; align-self: center; }
  li span { color: var(--muted); font-size: var(--fs-meta); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; direction: rtl; text-align: left; }
  .error { margin: 0 0 12px; color: var(--danger); font: var(--fs-body)/1.5 var(--label); }
  .actions { display: flex; gap: 8px; }
  .gap { flex: 1; }
  button { font: var(--fs-body) var(--label); padding: 6px 14px; cursor: pointer; background: transparent; border: 1px solid var(--line-hi); color: var(--text); }
  button:disabled { cursor: default; opacity: .6; }
  button.save { border-color: var(--accent); color: var(--bg); background: var(--accent); }
  button.save:hover:not(:disabled) { filter: brightness(1.1); }
  button.discard:hover:not(:disabled) { border-color: var(--danger); color: var(--danger); }
  kbd { font: var(--fs-label) var(--mono); opacity: .8; margin-left: 6px; }
</style>

<script lang="ts">
  import { answer, asking } from "./confirm.svelte";

  // ↩ / ⌘↩ answers yes, Esc no. Keys never reach the terminal while this is open.
  function onKey(e: KeyboardEvent) {
    if (!asking.q) return;
    if (e.key !== "Escape" && e.key !== "Enter") return;
    e.preventDefault(); e.stopPropagation();
    if (!e.repeat) answer(e.key === "Enter");
  }
</script>

<svelte:window onkeydowncapture={onKey} />

{#if asking.q}
  {@const q = asking.q}
  <div class="backdrop">
    <div class="popup" role="alertdialog" aria-labelledby="confirm-title" aria-describedby="confirm-detail">
      <div class="head" id="confirm-title">{q.title}</div>
      <pre id="confirm-detail">{q.detail}</pre>
      <div class="actions">
        <span class="gap"></span>
        <button onclick={() => answer(false)}>Cancel <kbd>esc</kbd></button>
        <button class="ok" class:danger={q.danger} onclick={() => answer(true)}>{q.ok} <kbd>↩</kbd></button>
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
  pre {
    margin: 0 0 12px; max-height: 30vh; overflow: auto; padding: 8px; border: 1px solid var(--line);
    font: var(--fs-body)/1.45 var(--mono); color: var(--text); white-space: pre-wrap; word-break: break-word;
  }
  .actions { display: flex; gap: 8px; }
  .gap { flex: 1; }
  button { font: var(--fs-body) var(--label); padding: 6px 14px; cursor: pointer; background: transparent; border: 1px solid var(--line-hi); color: var(--text); }
  button.ok { border-color: var(--accent); color: var(--bg); background: var(--accent); }
  button.ok.danger { border-color: var(--danger); background: var(--danger); }
  button.ok:hover { filter: brightness(1.1); }
  kbd { font: var(--fs-label) var(--mono); opacity: .8; margin-left: 6px; }
</style>

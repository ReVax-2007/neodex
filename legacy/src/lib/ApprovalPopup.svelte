<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { quit } from "./state.svelte";

  interface Req { id: number; agent: string; tool: string; input: any; cwd: string | null }
  let queue = $state<Req[]>([]);
  const current = $derived(queue[0]);
  const closed = new Set<number>();

  function add(r: Req) {
    if (!closed.has(r.id) && !queue.some((q) => q.id === r.id)) queue = [...queue, r].sort((x, y) => x.id - y.id);
  }

  onMount(() => {
    let alive = true;
    const a = listen<Req>("approval-request", (e) => add(e.payload));
    const b = listen<number>("approval-closed", (e) => {
      closed.add(e.payload);
      queue = queue.filter((r) => r.id !== e.payload);
    });
    // Requests that arrived before these listeners existed (startup, webview reload).
    Promise.all([a, b])
      .then(() => invoke<Req[]>("approval_pending"))
      .then((open) => alive && open.forEach(add))
      .catch(() => {});
    return () => { alive = false; a.then((f) => f()); b.then((f) => f()); };
  });

  // A new request ignores input briefly, so the second click of a double-click or a held
  // key meant for the previous popup can't answer one the user hasn't read yet.
  const ARM_MS = 500;
  let shownAt = 0;
  let shownId: number | undefined;
  $effect(() => {
    const id = current?.id;
    if (id !== shownId) { shownId = id; shownAt = performance.now(); }
  });

  function answer(allow: boolean) {
    const r = current;
    if (!r || performance.now() - shownAt < ARM_MS) return;
    queue = queue.slice(1);
    closed.add(r.id);
    invoke("approval_respond", { id: r.id, allow }).catch(() => {});
  }

  // Esc denies; allowing needs ⌘↩ or a click, so stray Enter presses meant for the terminal can't approve.
  function onKey(e: KeyboardEvent) {
    if (!current || quit.asking) return; // the quit prompt sits on top and owns the keys
    const deny = e.key === "Escape";
    const allow = e.key === "Enter" && e.metaKey;
    if (!deny && !allow) return;
    e.preventDefault(); e.stopPropagation();
    if (!e.repeat) answer(allow);
  }

  /** The most useful one-line summary of what the agent wants to do. */
  function summary(r: Req): { label: string; value: string } {
    const i = r.input ?? {};
    if (typeof i.command === "string") return { label: "Command", value: i.command };
    if (Array.isArray(i.command)) return { label: "Command", value: i.command.join(" ") };
    if (typeof i.file_path === "string") return { label: "File", value: i.file_path };
    if (typeof i.url === "string") return { label: "URL", value: i.url };
    if (typeof i.pattern === "string") return { label: "Pattern", value: i.pattern };
    return { label: "Input", value: JSON.stringify(i, null, 2) };
  }
  const detail = $derived(current?.input?.description ?? "");
</script>

<svelte:window onkeydowncapture={onKey} />

{#if current}
  {@const s = summary(current)}
  <div class="backdrop">
    <div class="popup" role="alertdialog" aria-labelledby="approval-title">
      <div class="head">
        <span id="approval-title">{current.agent} wants to use <b>{current.tool}</b></span>
        {#if queue.length > 1}<span class="count">1 of {queue.length}</span>{/if}
      </div>
      {#if detail}<p class="desc">{detail}</p>{/if}
      <small>{s.label}</small>
      <pre>{s.value}</pre>
      {#if current.cwd}<p class="cwd">in {current.cwd}</p>{/if}
      <div class="actions">
        <button class="deny" onclick={() => answer(false)}>Deny <kbd>esc</kbd></button>
        <button class="allow" onclick={() => answer(true)}>Allow <kbd>⌘↩</kbd></button>
      </div>
    </div>
  </div>
{/if}

<style>
  .backdrop { position: fixed; inset: 0; display: flex; align-items: flex-start; justify-content: center; padding-top: 12vh; background: rgba(0, 0, 0, .45); z-index: 50; }
  .popup {
    width: min(620px, 92vw); border: 1px solid var(--line-hi); background: var(--bg);
    box-shadow: 0 18px 48px rgba(0, 0, 0, .55); padding: 14px 16px;
    animation: pop .18s var(--ease-out);
  }
  @keyframes pop { from { transform: translateY(-6px); opacity: 0; } }
  .head { display: flex; justify-content: space-between; align-items: baseline; gap: 12px; font: var(--fs-value) var(--label); margin-bottom: 8px; }
  .head b { color: var(--accent); font-weight: 500; }
  .count { color: var(--muted); font-size: var(--fs-meta); white-space: nowrap; font-variant-numeric: tabular-nums; }
  .desc { margin: 0 0 12px; color: var(--text); font: var(--fs-body)/1.5 var(--label); }
  small { font: var(--fs-label) var(--label); letter-spacing: .14em; text-transform: uppercase; color: var(--muted); }
  pre {
    margin: 4px 0 8px; padding: 8px 10px; max-height: 40vh; overflow: auto; white-space: pre-wrap; word-break: break-word;
    background: var(--accent-faint); border: 1px solid var(--line-hi); font: var(--fs-body)/1.5 var(--mono); color: var(--text);
    -webkit-user-select: text; user-select: text;
  }
  .cwd { margin: 0 0 16px; color: var(--muted); font: var(--fs-meta) var(--mono); }
  .actions { display: flex; justify-content: flex-end; gap: 8px; }
  button { font: var(--fs-body) var(--label); padding: 6px 14px; cursor: pointer; background: transparent; border: 1px solid var(--line-hi); color: var(--text); }
  button.allow { border-color: var(--accent); color: var(--bg); background: var(--accent); }
  button.allow:hover { filter: brightness(1.1); }
  button.deny:hover { border-color: var(--danger); color: var(--danger); }
  kbd { font: var(--fs-label) var(--mono); opacity: .8; margin-left: 6px; }
</style>

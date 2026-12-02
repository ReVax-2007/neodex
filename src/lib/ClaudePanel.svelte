<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import type { ClaudeUsage } from "./stats";

  let usage = $state<ClaudeUsage | null>(null);
  let now = $state(Date.now());

  onMount(() => {
    // Cached result for a fresh UI; an event that arrived first is newer, so keep it.
    invoke<ClaudeUsage | null>("claude_usage").then((u) => { if (u && !usage) usage = u; }).catch(() => {});
    const un = listen<ClaudeUsage>("claude-usage", (e) => (usage = e.payload));
    const t = setInterval(() => (now = Date.now()), 30_000);
    return () => { un.then((f) => f()); clearInterval(t); };
  });

  function resetsIn(iso: string | null): string {
    if (!iso) return "";
    const ms = Date.parse(iso) - now;
    if (!(ms > 0)) return "resetting…";
    const m = Math.round(ms / 60_000), h = Math.floor(m / 60), d = Math.floor(h / 24);
    const rel = d ? `${d}d ${h % 24}h` : h ? `${h}h ${m % 60}m` : `${m}m`;
    const at = new Date(Date.parse(iso)).toLocaleString([], d ? { weekday: "short", hour: "numeric", minute: "2-digit" } : { hour: "numeric", minute: "2-digit" });
    return `resets in ${rel} · ${at}`;
  }
  // Backend errors are terse and sometimes raw; lead with what failed and how it recovers.
  // The poller re-reads the credentials and retries on every cycle, so "retries automatically" holds.
  function problem(err: string): string {
    if (err.startsWith("Network error")) return "Can't reach Anthropic. Check the connection; neoDEX retries automatically.";
    if (/not signed in|credentials/i.test(err)) return `${err}. Sign in to Claude Code; neoDEX picks it up on the next check.`;
    if (/refresh it|retrying/i.test(err)) return `${err}.`;
    return `${err}. neoDEX retries automatically.`;
  }
  const level = (p: number) => (p >= 90 ? "danger" : p >= 75 ? "warn" : "");
  const ago = $derived(usage?.updatedAt ? Math.max(0, Math.round((now - usage.updatedAt) / 60_000)) : null);
</script>

<section class="panel">
  <div class="title">Claude usage <b>{usage?.plan ? usage.plan.toUpperCase() + " plan" : ""}</b></div>
  {#if !usage}
    <p class="muted">Reading Claude usage…</p>
  {:else}
    {#each usage.limits as l (l.key)}
      <div class="limit">
        <div class="row"><span>{l.label}</span><span class="pct {level(l.percent)}">{l.percent.toFixed(0)}%</span></div>
        <div class="bar {level(l.percent)}"><div style:width="{Math.min(100, l.percent)}%"></div></div>
        <small>{resetsIn(l.resetsAt)}</small>
      </div>
    {/each}
    {#if usage.extra}
      <div class="limit">
        <div class="row">
          <span>Extra usage</span>
          <span class="pct">{usage.extra.enabled ? (usage.extra.percent != null ? usage.extra.percent.toFixed(0) + "%" : "on") : "off"}</span>
        </div>
        {#if usage.extra.enabled && usage.extra.monthlyLimit}
          <div class="bar"><div style:width="{Math.min(100, usage.extra.percent ?? 0)}%"></div></div>
          <small>{usage.extra.usedCredits ?? 0} of {usage.extra.monthlyLimit} credits this month</small>
        {/if}
      </div>
    {/if}
    {#if !usage.limits.length && !usage.error}<p class="muted">No limits reported for this account.</p>{/if}
    {#if usage.error}<p class="err" title={usage.error}>{problem(usage.error)}</p>{/if}
    {#if ago !== null}
      <p class="foot">{usage.error ? "Showing numbers from" : "Updated"} {ago === 0 ? "just now" : `${ago}m ago`}</p>
    {/if}
  {/if}
</section>

<style>
  .limit { margin-bottom: 10px; }
  .row { display: flex; justify-content: space-between; font: var(--fs-body) var(--label); margin-bottom: 4px; }
  .pct { font-variant-numeric: tabular-nums; color: var(--accent); }
  .pct.warn { color: var(--warn); }
  .pct.danger { color: var(--danger); }
  .bar.warn > div { background: var(--warn); }
  .bar.danger > div { background: var(--danger); }
  small { display: block; margin-top: 4px; font: var(--fs-label) var(--label); color: var(--muted); font-variant-numeric: tabular-nums; }
  .muted { color: var(--muted); font: var(--fs-meta) var(--label); margin: 4px 0; }
  .err { margin: 2px 0 4px; font: var(--fs-meta)/1.4 var(--label); color: var(--warn); }
  .foot { margin: 2px 0 0; font: var(--fs-label) var(--label); color: var(--muted); }
</style>

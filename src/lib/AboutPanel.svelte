<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { ui } from "./state.svelte";

  // A neofetch for the corner: this Mac, its shell and packages, and the theme's colours.
  interface About {
    user: string; host: string; os: string; kernel: string; model: string; chip: string; gpu: string;
    memory: string; displays: string[]; shell: string; packages: string; version: string;
  }

  let about = $state<About | null>(null);
  onMount(() => { invoke<About>("about").then((a) => (about = a)).catch(() => {}); });

  const LOGO = String.raw`
       ,
     .'/
 .-""-'-""-.
/           \
|          .'
|          :
|          '.
\           /
 '._.-""-._.'`.slice(1);

  const rows = $derived(about ? [
    ["Host", about.model],
    ["Chip", about.chip],
    ["GPU", about.gpu],
    ["Memory", about.memory],
    ...about.displays.map((d, i) => [i ? "" : "Display", d]),
    ["Shell", about.shell],
    ["Packages", about.packages],
    ["Terminal", `neoDEX ${about.version}`],
    ["Theme", ui.theme.name],
  ].filter(([, v]) => v) : []);

  const SWATCHES = ["--muted", "--text", "--accent-dim", "--accent", "--ok", "--warn", "--danger"];
</script>

<section class="panel about">
  <div class="title">This Mac</div>
  {#if !about}
    <p class="muted">Reading system details…</p>
  {:else}
    <div class="head">
      <pre class="logo" aria-hidden="true">{LOGO}</pre>
      <div class="id">
        <div class="who"><b>{about.user}</b>@<b>{about.host}</b></div>
        <div class="rule"></div>
        <div title={about.os}>{about.os}</div>
        <div class="dim" title={about.kernel}>{about.kernel}</div>
      </div>
    </div>
    <dl>
      {#each rows as [k, v]}
        <dt>{k}</dt><dd title={v}>{v}</dd>
      {/each}
    </dl>
    <div class="swatches" aria-hidden="true">
      {#each SWATCHES as s}<span style:background="var({s})"></span>{/each}
    </div>
  {/if}
</section>

<style>
  .about { flex: 1 0 auto; display: flex; flex-direction: column; gap: 8px; }
  .muted { margin: 4px 0 0; color: var(--muted); font: var(--fs-body) var(--label); }
  .head { display: flex; gap: 12px; align-items: center; min-width: 0; }
  .logo { margin: 0; flex-shrink: 0; font: 9px/1.15 var(--mono); color: var(--accent); }
  .id { min-width: 0; font: var(--fs-meta)/1.5 var(--mono); color: var(--text); }
  .id > div { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .who b { font-weight: 600; color: var(--accent); }
  .rule { height: 1px; margin: 3px 0 4px; background: var(--line-hi); }
  .dim { color: var(--muted); }
  dl { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 3px 10px; margin: 0; font: var(--fs-meta)/1.4 var(--mono); }
  dt { color: var(--accent-dim); }
  dd { margin: 0; color: var(--text); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .swatches { display: flex; max-width: 168px; }
  .swatches span { flex: 1; height: 8px; }
</style>

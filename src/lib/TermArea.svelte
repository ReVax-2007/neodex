<script lang="ts">
  import Terminal from "./Terminal.svelte";
  import { geometry, terms, type Layout, type Rect } from "./terms.svelte";

  // Every terminal tab, each laid out from its split tree. Only the active tab is shown;
  // the others stay mounted so their shells keep running.
  let { visible }: { visible: boolean } = $props();

  let area = $state<HTMLDivElement>();

  /** Drag a divider: set its split's ratio from the pointer position within the split's area. */
  function drag(e: PointerEvent, node: Exclude<Layout, { pane: number }>, r: Rect) {
    const el = e.currentTarget as HTMLElement;
    el.setPointerCapture(e.pointerId);
    const box = area!.getBoundingClientRect();
    const move = (ev: PointerEvent) => {
      const pct = node.dir === "row"
        ? ((ev.clientX - box.left) / box.width) * 100
        : ((ev.clientY - box.top) / box.height) * 100;
      const start = node.dir === "row" ? r.x : r.y, size = node.dir === "row" ? r.w : r.h;
      node.ratio = Math.min(0.85, Math.max(0.15, (pct - start) / size));
    };
    const up = () => { el.removeEventListener("pointermove", move); el.removeEventListener("pointerup", up); };
    el.addEventListener("pointermove", move);
    el.addEventListener("pointerup", up);
  }
</script>

<div class="area" bind:this={area}>
  {#each terms.tabs as tab (tab.id)}
    {@const g = geometry(tab.layout)}
    {@const zoomed = g.panes.some((p) => p.id === tab.zoomed) ? tab.zoomed : null}
    {@const multi = g.panes.length > 1 && zoomed === null}
    <div class="tab" class:hidden={!visible || terms.active !== tab.id}>
      {#each g.panes as p (p.id)}
        {@const z = zoomed === p.id}
        <div class="pane" class:focused={multi && tab.focus === p.id} class:hidden={zoomed !== null && !z}
          style:left="{z ? 0 : p.x}%" style:top="{z ? 0 : p.y}%" style:width="{z ? 100 : p.w}%" style:height="{z ? 100 : p.h}%">
          <Terminal paneId={p.id} />
        </div>
      {/each}
      {#if zoomed !== null}<div class="zoom-note">ZOOMED · ⇧⌘↩</div>{/if}
      {#each zoomed === null ? g.dividers : [] as d}
        <!-- svelte-ignore a11y_no_static_element_interactions -->
        <div class="divider {d.node.dir}" style:left="{d.x}%" style:top="{d.y}%"
          style:width={d.node.dir === "row" ? null : `${d.w}%`} style:height={d.node.dir === "row" ? `${d.h}%` : null}
          onpointerdown={(e) => drag(e, d.node, d.area)}></div>
      {/each}
    </div>
  {/each}
</div>

<style>
  .area { position: relative; flex: 1; min-height: 0; }
  .tab { position: absolute; inset: 0; }
  .tab.hidden { visibility: hidden; pointer-events: none; }
  .pane { position: absolute; overflow: hidden; border: 1px solid transparent; }
  .pane.focused { border-color: var(--line-hi); }
  .pane.hidden { visibility: hidden; pointer-events: none; }
  .zoom-note {
    position: absolute; right: 14px; bottom: 6px; z-index: 3; pointer-events: none;
    font: var(--fs-label) var(--label); letter-spacing: .08em; color: var(--muted);
  }
  .divider { position: absolute; z-index: 2; }
  .divider::after { content: ""; position: absolute; background: var(--line); }
  .divider.row { width: 7px; margin-left: -3px; cursor: col-resize; }
  .divider.row::after { left: 3px; top: 0; bottom: 0; width: 1px; }
  .divider.col { height: 7px; margin-top: -3px; cursor: row-resize; }
  .divider.col::after { top: 3px; left: 0; right: 0; height: 1px; }
  .divider:hover::after { background: var(--accent); }
</style>

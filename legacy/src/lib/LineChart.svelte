<script lang="ts">
  /** Small canvas line chart. Each series is drawn left→right, newest value at the right. */
  import { alpha } from "./themes";
  import { ui } from "./state.svelte";

  interface Series { data: number[]; color?: string; width?: number; fill?: boolean }
  /** `label` describes the chart's current values for screen readers; without one it's hidden from them. */
  let { series, max, height = 46, label }: { series: Series[]; max: number; height?: number; label?: string } = $props();

  let canvas: HTMLCanvasElement;
  let width = $state(0);

  $effect(() => {
    if (!canvas || !width) return;
    const dpr = devicePixelRatio || 1;
    canvas.width = width * dpr;
    canvas.height = height * dpr;
    const ctx = canvas.getContext("2d")!;
    ctx.scale(dpr, dpr);
    ctx.strokeStyle = alpha(ui.theme.accent, 0.08);
    ctx.lineWidth = 1;
    for (let y = 1; y < 4; y++) {
      ctx.beginPath(); ctx.moveTo(0, Math.round((height / 4) * y) + 0.5); ctx.lineTo(width, Math.round((height / 4) * y) + 0.5); ctx.stroke();
    }
    const top = Math.max(max, 1e-9);
    for (const s of series) {
      if (s.data.length < 2) continue;
      const step = width / (s.data.length - 1);
      ctx.beginPath();
      s.data.forEach((v, i) => {
        const x = i * step, y = height - (Math.min(v, top) / top) * (height - 2) - 1;
        i ? ctx.lineTo(x, y) : ctx.moveTo(x, y);
      });
      ctx.strokeStyle = s.color ?? ui.theme.accent;
      ctx.lineWidth = s.width ?? 1.2;
      ctx.stroke();
      if (s.fill) {
        ctx.lineTo(width, height); ctx.lineTo(0, height); ctx.closePath();
        ctx.fillStyle = alpha(s.color ?? ui.theme.accent, 0.1); ctx.fill();
      }
    }
  });
</script>

<div bind:clientWidth={width}><canvas bind:this={canvas} style:height="{height}px" style:width="100%" role={label ? "img" : undefined} aria-label={label} aria-hidden={label ? undefined : "true"}></canvas></div>

<style>
  canvas { display: block; }
</style>

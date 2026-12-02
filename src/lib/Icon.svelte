<script lang="ts" module>
  // One stroke family for every UI icon: 16×16 grid, 1.5 stroke, round caps.
  const PATHS = {
    close: "M4 4l8 8M12 4l-8 8",
    grid: "M2.5 2.5h4.5v4.5H2.5zM9 2.5h4.5v4.5H9zM2.5 9h4.5v4.5H2.5zM9 9h4.5v4.5H9z",
    list: "M2.5 4h11M2.5 8h11M2.5 12h11",
    up: "M8 13V3.5M4 7.5l4-4 4 4",
    folder: "M1.75 4.25h4.5l1.5 1.5h6.5v7.5H1.75z",
    file: "M3.75 1.75h5.5l3 3v9.5h-8.5zM9.25 1.75v3h3",
    pin: "M5.5 2h5M6.5 2v4.25L4 9h8L9.5 6.25V2M8 9v5",
    more: "M3.5 8h.01M8 8h.01M12.5 8h.01",
    external: "M9 2.5h4.5V7M13.5 2.5 7.5 8.5M12 9.5v4H2.5V4h4",
  } as const;
  export type IconName = keyof typeof PATHS;
</script>

<script lang="ts">
  let { name, size = 14 }: { name: IconName; size?: number } = $props();
</script>

<svg class="icon" width={size} height={size} viewBox="0 0 16 16" aria-hidden="true">
  <path d={PATHS[name]} />
</svg>

<style>
  .icon { display: inline-block; flex-shrink: 0; vertical-align: -2px; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }
</style>

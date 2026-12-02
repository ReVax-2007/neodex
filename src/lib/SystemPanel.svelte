<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import type { Snapshot, SystemInfo } from "./stats";
  import { duration } from "./format";
  import LineChart from "./LineChart.svelte";

  const HISTORY = 50;
  const DOTS = 40 * 6;
  const GIB = 1024 ** 3;

  // Calm display: values are smoothed (exponential moving average) and the process
  // list only re-orders every few samples, so the panel doesn't jitter.
  const SMOOTH = 0.35;
  const RESORT_EVERY = 3;
  const ema = (prev: number | undefined, next: number) => (prev === undefined ? next : prev + SMOOTH * (next - prev));

  interface Row { pid: number; name: string; cpu: number; memPct: number }

  let info = $state<SystemInfo | null>(null);
  let snap = $state<Snapshot | null>(null);
  let groupHist = $state<number[][]>([[], []]);
  let cores = $state<number[]>([]);
  let rows = $state<Row[]>([]);
  let now = $state(new Date());
  const cpuEma = new Map<number, number>();
  let samples = 0;

  function update(s: Snapshot) {
    snap = s;
    cores = s.cpuCores.map((v, i) => ema(cores[i], v));
    const half = Math.ceil(cores.length / 2);
    const avg = (xs: number[]) => (xs.length ? xs.reduce((a, b) => a + b, 0) / xs.length : 0);
    groupHist = [cores.slice(0, half), cores.slice(half)].map((g, i) => [...(groupHist[i] ?? []).slice(-(HISTORY - 1)), avg(g)]);

    const seen = new Set<number>();
    for (const p of s.top) { cpuEma.set(p.pid, ema(cpuEma.get(p.pid), p.cpu)); seen.add(p.pid); }
    for (const pid of cpuEma.keys()) if (!seen.has(pid)) cpuEma.set(pid, ema(cpuEma.get(pid), 0));
    const byPid = new Map(s.top.map((p) => [p.pid, p]));
    if (samples++ % RESORT_EVERY === 0 || rows.length === 0) {
      rows = s.top
        .map((p) => ({ pid: p.pid, name: p.name, cpu: cpuEma.get(p.pid) ?? p.cpu, memPct: p.memPct }))
        .sort((a, b) => b.cpu - a.cpu);
      for (const pid of cpuEma.keys()) if (!byPid.has(pid) && (cpuEma.get(pid) ?? 0) < 0.5) cpuEma.delete(pid);
    } else {
      rows = rows.map((r) => ({ ...r, cpu: cpuEma.get(r.pid) ?? r.cpu, memPct: byPid.get(r.pid)?.memPct ?? r.memPct }));
    }
  }

  onMount(() => {
    invoke<SystemInfo>("system_info").then((i) => (info = i));
    const clock = setInterval(() => (now = new Date()), 1000);
    const unlisten = listen<Snapshot>("stats", (e) => update(e.payload));
    return () => { clearInterval(clock); unlisten.then((f) => f()); };
  });

  // Two graphs, each the average of half the cores (like the original's "#1-2 / #3-4").
  const groups = $derived.by(() => {
    const half = Math.ceil(cores.length / 2);
    return [cores.length ? [1, half] : null, cores.length > half ? [half + 1, cores.length] : null]
      .map((r, i) => r && { label: `${r[0]}–${r[1]}`, avg: groupHist[i]?.at(-1) ?? 0, series: [{ data: groupHist[i] ?? [], fill: true, width: 1.4 }] })
      .filter((g) => g !== null);
  });

  const time = $derived(now.toLocaleTimeString([], { hour12: false }));
  const memUsedDots = $derived(snap ? Math.round((snap.memUsed / snap.memTotal) * DOTS) : 0);
  const ghz = (mhz: number) => (mhz ? (mhz / 1000).toFixed(2) + "GHz" : "--");
  const batt = $derived(snap?.power.battery ?? null);
  const STATE = { charging: "Charging", charged: "Charged", ac: "On power", battery: "On battery" } as const;
  const hm = (m: number) => `${Math.floor(m / 60)}:${String(m % 60).padStart(2, "0")}`;
  const timeLeft = $derived(
    !batt ? "" : batt.state === "charging" ? (batt.minutes != null ? `${hm(batt.minutes)} to full` : "estimating…")
      : batt.state === "battery" ? (batt.minutes != null ? `${hm(batt.minutes)} left` : "estimating…") : "",
  );
  const battLevel = $derived(!batt || batt.state !== "battery" ? "" : batt.percent <= 10 ? "danger" : batt.percent <= 20 ? "warn" : "");
  const watts = (w: number | null) => (w == null ? "--" : `${w > 0 ? "+" : w < 0 ? "−" : ""}${Math.abs(w).toFixed(1)} W`);
  const devLevel = (p: number) => (p <= 10 ? "danger" : p <= 20 ? "warn" : "");
</script>

<section class="panel">
  <div class="title">System</div>
  <div class="clock">
    {#each time.split("") as ch, i (i)}<span class:sep={ch === ":"}>{ch}</span>{/each}
  </div>
  <div class="cells">
    <div class="cell"><small>{now.getFullYear()}</small><span>{now.toLocaleDateString([], { month: "short", day: "numeric" }).toUpperCase()}</span></div>
    <div class="cell"><small>Uptime</small><span>{snap ? duration(snap.uptime) : "--"}</span></div>
    <div class="cell"><small>Type</small><span>{info ? "macos" : "--"}</span></div>
    <div class="cell right"><small>{batt ? STATE[batt.state] : "Power"}</small><span class={battLevel}>{batt ? `${batt.percent}%` : snap ? "AC" : "--"}</span></div>
  </div>
  <div class="cells">
    <div class="cell minor"><small>Manufacturer</small><span>{info?.manufacturer ?? "--"}</span></div>
    <div class="cell minor"><small>Model</small><span>{info?.model ?? "--"}</span></div>
    <div class="cell minor right"><small>Chassis</small><span>{info?.chassis ?? "--"}</span></div>
  </div>
</section>

<section class="panel">
  <div class="title">CPU usage <b>{info?.cpuBrand ?? ""}</b></div>
  {#each groups as g (g!.label)}
    <div class="cpu-row">
      <div class="cpu-label"><span>Cores {g!.label}</span><small>avg {g!.avg.toFixed(0)}%</small></div>
      <div class="cpu-graph"><LineChart series={g!.series} max={100} height={40} /></div>
    </div>
  {/each}
  <div class="cells">
    <div class="cell"><small>Temp</small><span>{snap?.tempC ? snap.tempC.toFixed(0) + "°C" : "--"}</span></div>
    {#if snap?.cpuFreqMax || !info?.perfCores}
      <div class="cell"><small>Min</small><span>{snap ? ghz(snap.cpuFreqMin) : "--"}</span></div>
      <div class="cell"><small>Max</small><span>{snap ? ghz(snap.cpuFreqMax) : "--"}</span></div>
    {:else}
      <div class="cell"><small>P-cores</small><span>{info.perfCores}</span></div>
      <div class="cell"><small>E-cores</small><span>{info.effCores ?? "--"}</span></div>
    {/if}
    <div class="cell right"><small>Tasks</small><span>{snap?.processCount ?? "--"}</span></div>
  </div>
</section>

<section class="panel">
  <div class="title">Memory <b>{snap ? `using ${(snap.memUsed / GIB).toFixed(1)} out of ${(snap.memTotal / GIB).toFixed(1)} GiB` : ""}</b></div>
  <div class="dots">
    {#each { length: DOTS } as _, i (i)}<i class:on={i < memUsedDots}></i>{/each}
  </div>
  <div class="swap">
    <small>SWAP</small>
    <div class="bar"><div style:width="{snap && snap.swapTotal ? (snap.swapUsed / snap.swapTotal) * 100 : 0}%"></div></div>
    <small>{snap ? (snap.swapUsed / GIB).toFixed(1) : "-"} GiB</small>
  </div>
</section>

{#if batt || snap?.power.devices.length}
  <section class="panel">
    <div class="title">{batt ? "Battery" : "Accessories"} <b>{batt ? [STATE[batt.state], snap?.power.lowPowerMode && "Low Power Mode"].filter(Boolean).join(" · ") : ""}</b></div>
    {#if batt}
      <div class="batt">
        <span class="pct {battLevel}">{batt.percent}<small>%</small></span>
        <div class="bar {battLevel}" class:charging={batt.state === "charging"}><div style:width="{batt.percent}%"></div></div>
        <small class="left">{timeLeft}</small>
      </div>
      <div class="cells">
        <div class="cell"><small>Health</small><span>{batt.healthPct != null ? batt.healthPct.toFixed(0) + "%" : "--"}</span></div>
        <div class="cell"><small>Cycles</small><span>{batt.cycles ?? "--"}</span></div>
        <div class="cell"><small>Temp</small><span>{batt.tempC != null ? batt.tempC.toFixed(0) + "°C" : "--"}</span></div>
        <div class="cell right"><small>{batt.watts != null && batt.watts < 0 ? "Draw" : "Charge"}</small><span>{watts(batt.watts)}</span></div>
      </div>
      <div class="cells">
        <div class="cell minor"><small>Capacity</small><span>{batt.capacityMah ?? "--"} / {batt.designMah ?? "--"} mAh</span></div>
        <div class="cell minor right"><small>Adapter</small><span>{batt.adapterWatts ? `${batt.adapterWatts} W` : batt.state === "battery" ? "none" : "--"}</span></div>
      </div>
    {/if}
    {#each snap?.power.devices ?? [] as d (d.name)}
      <div class="device">
        <span>{d.name}</span>
        <div class="bar {devLevel(d.percent)}"><div style:width="{d.percent}%"></div></div>
        <small class={devLevel(d.percent)}>{d.percent}%</small>
      </div>
    {/each}
  </section>
{/if}

<section class="panel grow">
  <div class="title">Top processes <b>by CPU</b></div>
  <table>
    <thead><tr><th class="pid">PID</th><th class="name">Name</th><th>CPU</th><th>Mem</th></tr></thead>
    <tbody>
      {#each rows as p (p.pid)}
        <tr><td class="pid">{p.pid}</td><td class="name">{p.name}</td><td>{p.cpu.toFixed(0)}%</td><td>{p.memPct.toFixed(1)}%</td></tr>
      {/each}
    </tbody>
  </table>
</section>

<style>
  .grow { flex: 1; min-height: 0; overflow: hidden; }
  .clock { display: flex; justify-content: center; font: 200 var(--fs-clock)/1 var(--label); color: var(--text); letter-spacing: .02em; padding: 8px 0 16px; font-variant-numeric: tabular-nums; }
  .clock .sep { color: var(--accent-dim); padding: 0 4px; }
  .cpu-row { display: grid; grid-template-columns: 72px 1fr; align-items: center; gap: 8px; margin-bottom: 6px; }
  .cpu-row + .cells { margin-top: 10px; }
  .cpu-label span { display: block; font: var(--fs-body) var(--label); white-space: nowrap; }
  .cpu-label small { display: block; margin-top: 2px; color: var(--muted); font: var(--fs-label) var(--label); font-variant-numeric: tabular-nums; }
  .batt { display: grid; grid-template-columns: auto 1fr auto; align-items: center; gap: 10px; margin: 2px 0 10px; }
  .pct { font: 300 26px/1 var(--label); color: var(--text); font-variant-numeric: tabular-nums; }
  .pct small { font-size: var(--fs-body); color: var(--muted); margin-left: 1px; }
  .batt .bar { height: 6px; }
  .batt .left, .device small { font: var(--fs-meta) var(--mono); color: var(--muted); white-space: nowrap; font-variant-numeric: tabular-nums; }
  .bar.charging > div { background: var(--ok); }
  .bar.warn > div { background: var(--warn); }
  .bar.danger > div { background: var(--danger); }
  .warn { color: var(--warn) !important; }
  .danger { color: var(--danger) !important; }
  .device { display: grid; grid-template-columns: 1fr 80px 36px; align-items: center; gap: 8px; margin-top: 6px; font: var(--fs-body) var(--label); }
  .device span { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .device small { text-align: right; }
  .dots { display: grid; grid-template-columns: repeat(40, 1fr); gap: 2px; margin: 0 0 10px; }
  .dots i { aspect-ratio: 1; background: var(--accent-faint); border-radius: 1px; }
  .dots i.on { background: var(--accent-dim); }
  .swap { display: grid; grid-template-columns: auto 1fr auto; align-items: center; gap: 8px; }
  .swap small { font: var(--fs-label) var(--label); letter-spacing: .1em; color: var(--muted); font-variant-numeric: tabular-nums; }
  table { width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; }
  th { padding: 0 0 4px; font: var(--fs-label) var(--label); letter-spacing: .1em; text-transform: uppercase; color: var(--muted); text-align: right; }
  th.pid, th.name { text-align: left; }
  td { padding: 2px 0; white-space: nowrap; font: var(--fs-body) var(--label); }
  .pid { color: var(--muted); width: 54px; }
  td.name { max-width: 120px; overflow: hidden; text-overflow: ellipsis; }
  td:nth-child(n + 3), th:nth-child(n + 3) { text-align: right; width: 56px; }
</style>

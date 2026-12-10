<script lang="ts">
  import { onMount } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import type { NetSnapshot } from "./stats";
  import { bytes, rate } from "./format";
  import { ui } from "./state.svelte";
  import LineChart from "./LineChart.svelte";

  const HISTORY = 60;
  const SMOOTH = 0.4;
  let net = $state<NetSnapshot | null>(null);
  let rx = $state<number[]>([]);
  let tx = $state<number[]>([]);
  // Graph scale rises immediately but falls slowly, so the chart doesn't keep rescaling.
  let peak = $state(64 * 1024);

  onMount(() => {
    const unlisten = listen<NetSnapshot>("net", (e) => {
      const n = e.payload;
      const r = rx.length ? rx.at(-1)! + SMOOTH * (n.rxPerSec - rx.at(-1)!) : n.rxPerSec;
      const t = tx.length ? tx.at(-1)! + SMOOTH * (n.txPerSec - tx.at(-1)!) : n.txPerSec;
      net = n;
      rx = [...rx.slice(-(HISTORY - 1)), r];
      tx = [...tx.slice(-(HISTORY - 1)), t];
      peak = Math.max(64 * 1024, Math.max(r, t) * 1.25, peak * 0.97);
    });
    return () => void unlisten.then((f) => f());
  });
</script>

<section class="panel">
  <div class="title">Network status <b>Interface: {net?.interface ?? "--"}</b></div>
  <div class="cells">
    <div class="cell"><small>State</small><span class:offline={net && !net.online}>{net ? (net.online ? "ONLINE" : "OFFLINE") : "--"}</span></div>
    <div class="cell"><small>IPv4</small><span>{net?.ipv4 ?? "--.--.--.--"}</span></div>
    <div class="cell right"><small>Ping</small><span>{net?.pingMs != null ? net.pingMs.toFixed(0) + "ms" : "--"}</span></div>
  </div>
  <div class="cells addr">
    <div class="cell"><small>Public IP</small><span class="sel">{net?.publicIp ?? "--"}</span></div>
    <div class="cell right"><small>DNS</small><span class="sel">{net?.dns.length ? net.dns.slice(0, 2).join(", ") : "--"}</span></div>
  </div>
</section>

<section class="panel">
  <div class="title">Network traffic <b class="legend"><i class="down"></i>down <i class="up"></i>up</b></div>
  <LineChart max={peak} height={90} label={rx.length ? `Network traffic, ${rate(rx.at(-1)!)} down, ${rate(tx.at(-1)!)} up` : "Network traffic, no data yet"} series={[
    { data: rx, fill: true },
    { data: tx, color: ui.theme.warn },
  ]} />
  <div class="cells">
    <div class="cell"><small>Down</small><span>{rx.length ? rate(rx.at(-1)!) : "--"}</span></div>
    <div class="cell"><small>Up</small><span class="up">{tx.length ? rate(tx.at(-1)!) : "--"}</span></div>
    <div class="cell minor right"><small>Total</small><span>{net ? `${bytes(net.rxTotal)} / ${bytes(net.txTotal)}` : "--"}</span></div>
  </div>
</section>

<style>
  .offline { color: var(--danger) !important; }
  .up { color: var(--warn) !important; }
  .sel { -webkit-user-select: text; user-select: text; }
  .cells.addr .cell span { font-size: var(--fs-body); }
  .legend { display: flex; align-items: center; gap: 6px; }
  .legend i { display: inline-block; width: 10px; height: 2px; background: var(--accent); }
  .legend i.up { margin-left: 6px; background: var(--warn); }
</style>

/** Mirrors the structs in src-tauri/src/{stats,net}.rs. */
export interface Proc { pid: number; name: string; cpu: number; mem: number; memPct: number }
/** A `find_processes` row: any process, not just the top 8. */
export interface ProcMatch extends Proc { user: string | null }
export interface Battery {
  percent: number;
  state: "charging" | "charged" | "ac" | "battery";
  minutes: number | null;
  healthPct: number | null;
  capacityMah: number | null;
  designMah: number | null;
  cycles: number | null;
  tempC: number | null;
  /** Into (+) or out of (−) the battery. */
  watts: number | null;
  adapterWatts: number | null;
}
export interface Power { battery: Battery | null; lowPowerMode: boolean; devices: { name: string; percent: number }[] }
export interface Snapshot {
  cpuFreqMin: number;
  cpuFreqMax: number;
  tempC: number | null;
  power: Power;
  cpuTotal: number;
  cpuCores: number[];
  memUsed: number;
  memTotal: number;
  swapUsed: number;
  swapTotal: number;
  load: [number, number, number];
  uptime: number;
  processCount: number;
  /** Busiest by CPU. */
  top: Proc[];
  /** Largest by memory. */
  topMem: Proc[];
}
export interface SystemInfo {
  os: string; osVersion: string; hostname: string; manufacturer: string;
  model: string; chassis: string; cpuBrand: string; cores: number;
  perfCores: number | null; effCores: number | null;
}
export interface NetSnapshot {
  online: boolean; interface: string | null; ipv4: string | null; pingMs: number | null;
  rxPerSec: number; txPerSec: number; rxTotal: number; txTotal: number;
  publicIp: string | null; dns: string[];
}

export interface ClaudeLimit { key: string; label: string; percent: number; resetsAt: string | null }
export interface ClaudeUsage {
  plan: string | null;
  limits: ClaudeLimit[];
  extra: { enabled: boolean; usedCredits: number | null; monthlyLimit: number | null; percent: number | null } | null;
  updatedAt: number | null;
  error: string | null;
  /** While rate limited: when the next try happens (ms since the epoch). */
  retryAt: number | null;
}

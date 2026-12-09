// System stats from the shared Rust core (native/corelib), smoothed for display the same
// way as the web app's System panel.

import AppKit
import CNeodexCore

struct Proc: Codable, Identifiable {
    let pid: UInt32
    let name: String
    var cpu: Double
    var mem: UInt64
    var memPct: Double
    var user: String?
    var id: UInt32 { pid }
}

struct Battery: Codable {
    let percent: Int
    let state: String // charging, charged, ac, battery
    let minutes: Int?
    let healthPct: Double?
    let capacityMah: Int?
    let designMah: Int?
    let cycles: Int?
    let tempC: Double?
    let watts: Double?
    let adapterWatts: Double?
}

struct Device: Codable {
    let name: String
    let percent: Int
}

struct Power: Codable {
    let battery: Battery?
    let lowPowerMode: Bool
    let devices: [Device]
}

struct Snapshot: Codable {
    let cpuFreqMin: UInt64
    let cpuFreqMax: UInt64
    let tempC: Double?
    let power: Power
    let cpuTotal: Double
    let cpuCores: [Double]
    let memUsed: UInt64
    let memTotal: UInt64
    let swapUsed: UInt64
    let swapTotal: UInt64
    let load: [Double]
    let uptime: UInt64
    let processCount: Int
    let top: [Proc]
    let topMem: [Proc]
}

struct SystemInfo: Codable {
    let os: String
    let osVersion: String
    let hostname: String
    let manufacturer: String
    let model: String
    let chassis: String
    let cpuBrand: String
    let cores: Int
    let perfCores: Int?
    let effCores: Int?
}

/// How often background work repeats: seconds while neoDEX is in front, behind other
/// apps, and hidden or minimized.
@MainActor
enum Pace {
    static func every(_ focused: Double, _ unfocused: Double, _ hidden: Double) -> Double {
        let visible = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized } && !NSApp.isHidden
        return !visible ? hidden : NSApp.isActive ? focused : unfocused
    }
}

/// Calls into the Rust core: a JSON string, decoded, then freed.
enum Core {
    static func decode<T: Decodable>(_ p: UnsafeMutablePointer<CChar>?) -> T? {
        guard let p else { return nil }
        defer { neodex_string_free(p) }
        return try? JSONDecoder().decode(T.self, from: Data(bytes: p, count: strlen(p)))
    }

    static func string(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { neodex_string_free(p) }
        return String(cString: p)
    }

    static func findProcesses(_ query: String, sort: String) -> [Proc] {
        decode(neodex_find_processes(query, sort)) ?? []
    }

    /// nil when done, else why not.
    static func kill(_ pid: UInt32, force: Bool) -> String? {
        guard let p = neodex_kill_process(pid, force) else { return nil }
        defer { neodex_string_free(p) }
        return String(cString: p)
    }
}

/// The Rust sampler, used only on the stats queue.
private struct SamplerRef: @unchecked Sendable {
    let ptr: OpaquePointer
}

@MainActor
final class StatsModel: ObservableObject {
    static let history = 50
    private static let smooth = 0.35
    private static let resortEvery = 3

    @Published private(set) var info: SystemInfo?
    @Published private(set) var snap: Snapshot?
    @Published private(set) var cores: [Double] = []
    /// Average busy % of each half of the cores, oldest first.
    @Published private(set) var groupHistory: [[Double]] = [[], []]
    @Published private(set) var rows: [Proc] = []
    @Published var sortByMemory = UserDefaults.standard.string(forKey: "procSort") == "mem" {
        didSet {
            UserDefaults.standard.set(sortByMemory ? "mem" : "cpu", forKey: "procSort")
            if let snap { resort(snap) }
            refreshMatches()
        }
    }
    @Published var filter = "" { didSet { refreshMatches() } }
    @Published private(set) var matches: [Proc]?

    private var cpuEma: [UInt32: Double] = [:]
    private var samples = 0
    private let queue = DispatchQueue(label: "neodex.stats")
    private nonisolated(unsafe) var sampler: OpaquePointer?

    init() {
        queue.async { [weak self] in
            let s = neodex_sampler_new()
            let info: SystemInfo? = Core.decode(neodex_system_info())
            DispatchQueue.main.async {
                guard let self else { return }
                self.sampler = s
                self.info = info
                self.tick()
            }
        }
    }

    /// Sample, then again in 2 s while neoDEX is in front, 5 s behind other apps, 30 s hidden.
    private func tick() {
        guard let sampler else { return }
        let s = SamplerRef(ptr: sampler)
        queue.async { [weak self] in
            let snap: Snapshot? = Core.decode(neodex_sample(s.ptr))
            DispatchQueue.main.async {
                guard let self else { return }
                if let snap { self.update(snap) }
                let every = Pace.every(2, 5, 30)
                DispatchQueue.main.asyncAfter(deadline: .now() + every) { [weak self] in self?.tick() }
                if self.filter.trimmingCharacters(in: .whitespaces) != "" { self.refreshMatches() }
            }
        }
    }

    private func ema(_ prev: Double?, _ next: Double) -> Double {
        guard let prev else { return next }
        return prev + Self.smooth * (next - prev)
    }

    private func update(_ s: Snapshot) {
        snap = s
        cores = s.cpuCores.enumerated().map { i, v in ema(i < cores.count ? cores[i] : nil, v) }
        let half = (cores.count + 1) / 2
        let groups = [Array(cores.prefix(half)), Array(cores.dropFirst(half))]
        groupHistory = groups.enumerated().map { i, g in
            let avg = g.isEmpty ? 0 : g.reduce(0, +) / Double(g.count)
            return Array((groupHistory[i] + [avg]).suffix(Self.history))
        }

        var byPid: [UInt32: Proc] = [:]
        for p in s.top + s.topMem { byPid[p.pid] = p }
        for p in byPid.values { cpuEma[p.pid] = ema(cpuEma[p.pid], p.cpu) }
        for pid in cpuEma.keys where byPid[pid] == nil { cpuEma[pid] = ema(cpuEma[pid], 0) }
        if samples % Self.resortEvery == 0 || rows.isEmpty {
            resort(s)
            for (pid, v) in cpuEma where byPid[pid] == nil && v < 0.5 { cpuEma[pid] = nil }
        } else {
            rows = rows.map { r in
                var r = r
                r.cpu = cpuEma[r.pid] ?? r.cpu
                if let p = byPid[r.pid] {
                    r.mem = p.mem
                    r.memPct = p.memPct
                }
                return r
            }
        }
        samples += 1
    }

    private func resort(_ s: Snapshot) {
        let src = sortByMemory ? s.topMem : s.top
        rows = src.map { p in
            var p = p
            p.cpu = cpuEma[p.pid] ?? p.cpu
            return p
        }.sorted { sortByMemory ? $0.mem > $1.mem : $0.cpu > $1.cpu }
    }

    private var matchSeq = 0

    func refreshMatches() {
        let query = filter.trimmingCharacters(in: .whitespaces)
        matchSeq += 1
        guard !query.isEmpty else {
            matches = nil
            return
        }
        let seq = matchSeq, sort = sortByMemory ? "mem" : "cpu"
        queue.async { [weak self] in
            let found = Core.findProcesses(query, sort: sort)
            DispatchQueue.main.async {
                guard let self, seq == self.matchSeq else { return }
                self.matches = found
            }
        }
    }

    func removeRow(_ pid: UInt32) {
        rows.removeAll { $0.pid == pid }
        matches?.removeAll { $0.pid == pid }
    }
}

enum Format {
    static func bytes(_ n: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var v = Double(n), i = 0
        while v >= 1024 && i < units.count - 1 {
            v /= 1024
            i += 1
        }
        return String(format: i == 0 ? "%.0f %@" : "%.1f %@", v, units[i])
    }

    static func duration(_ s: UInt64) -> String {
        let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
        return d > 0 ? "\(d)d \(h)h" : String(format: "%d:%02d", h, m)
    }

    static func hm(_ minutes: Int) -> String { String(format: "%d:%02d", minutes / 60, minutes % 60) }
}

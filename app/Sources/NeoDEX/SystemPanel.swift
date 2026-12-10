// The left column: clock and machine, CPU, memory, battery, top processes. A port of
// legacy/src/lib/SystemPanel.svelte.

import AppKit
import SwiftUI

struct SystemColumn: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel

    var body: some View {
        VStack(spacing: 10) {
            ClockPanel()
            CPUPanel()
            MemoryPanel()
            if ui.shows("battery"), stats.snap?.power.battery != nil || !(stats.snap?.power.devices.isEmpty ?? true) {
                BatteryPanel()
            }
            if ui.shows("processes") { ProcessPanel() }
        }
    }
}

private let batteryState = ["charging": "Charging", "charged": "Charged", "ac": "On power", "battery": "On battery"]

private func batteryLevel(_ b: Battery?, _ p: Palette) -> Color? {
    guard let b, b.state == "battery" else { return nil }
    return b.percent <= 10 ? p.danger : b.percent <= 20 ? p.warn : nil
}

struct ClockPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel

    var body: some View {
        let p = ui.palette
        let batt = stats.snap?.power.battery
        Panel(title: "System") {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let now = ctx.date
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ForEach(Array(now.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)).enumerated()), id: \.offset) { _, ch in
                            Text(String(ch))
                                .foregroundColor(ch == ":" ? p.accentDim : p.text)
                                .padding(.horizontal, ch == ":" ? 4 : 0)
                        }
                    }
                    .font(Type.ui(Type.clock, .ultraLight))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                    Cells {
                        Cell(label: now.formatted(.dateTime.year()), value: now.formatted(.dateTime.month(.abbreviated).day()).uppercased())
                        Gap()
                        Cell(label: "Uptime", value: stats.snap.map { Format.duration($0.uptime) } ?? "--")
                        Gap()
                        Cell(label: "Type", value: stats.info == nil ? "--" : "macos")
                        Gap()
                        Cell(label: batt.flatMap { batteryState[$0.state] } ?? "Power",
                             value: batt.map { "\($0.percent)%" } ?? (stats.snap == nil ? "--" : "AC"),
                             trailing: true, tint: batteryLevel(batt, p))
                    }
                }
            }
            Cells {
                Cell(label: "Manufacturer", value: stats.info?.manufacturer ?? "--", minor: true)
                Gap()
                Cell(label: "Model", value: stats.info?.model ?? "--", minor: true)
                Gap()
                Cell(label: "Chassis", value: stats.info?.chassis ?? "--", minor: true, trailing: true)
            }
            .padding(.bottom, -10)
        }
    }
}

struct CPUPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel

    private func ghz(_ mhz: UInt64) -> String { mhz > 0 ? String(format: "%.2fGHz", Double(mhz) / 1000) : "--" }

    var body: some View {
        let p = ui.palette
        let n = stats.cores.count, half = (n + 1) / 2
        let groups: [(String, Int)] = [n > 0 ? ("1–\(half)", 0) : nil, n > half ? ("\(half + 1)–\(n)", 1) : nil].compactMap { $0 }
        Panel(title: "CPU usage", detail: stats.info?.cpuBrand ?? "") {
            ForEach(groups, id: \.0) { label, i in
                let hist = stats.groupHistory[i]
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cores \(label)").font(Type.ui(Type.body)).foregroundColor(p.text).lineLimit(1)
                        Text("avg \(Int((hist.last ?? 0).rounded()))%").font(Type.ui(Type.label)).monospacedDigit().foregroundColor(p.muted)
                    }
                    .frame(width: 72, alignment: .leading)
                    LineChart(data: hist, max: 100)
                        .accessibilityLabel("CPU cores \(label), average \(Int((hist.last ?? 0).rounded()))% busy")
                }
                .padding(.bottom, 6)
            }
            Cells {
                Cell(label: "Temp", value: stats.snap?.tempC.map { String(format: "%.0f°C", $0) } ?? "--")
                Gap()
                if (stats.snap?.cpuFreqMax ?? 0) > 0 || stats.info?.perfCores == nil {
                    Cell(label: "Min", value: stats.snap.map { ghz($0.cpuFreqMin) } ?? "--")
                    Gap()
                    Cell(label: "Max", value: stats.snap.map { ghz($0.cpuFreqMax) } ?? "--")
                } else {
                    Cell(label: "P-cores", value: stats.info?.perfCores.map(String.init) ?? "--")
                    Gap()
                    Cell(label: "E-cores", value: stats.info?.effCores.map(String.init) ?? "--")
                }
                Gap()
                Cell(label: "Tasks", value: stats.snap.map { "\($0.processCount)" } ?? "--", trailing: true)
            }
            .padding(.top, 4)
            .padding(.bottom, -10)
        }
    }
}

struct MemoryPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel
    private let gib = 1024.0 * 1024 * 1024
    private let columns = 40, rows = 6

    var body: some View {
        let p = ui.palette
        let s = stats.snap
        let used = s.map { Double($0.memUsed) / Double(max($0.memTotal, 1)) } ?? 0
        let on = Int((used * Double(columns * rows)).rounded())
        Panel(title: "Memory", detail: s.map { String(format: "using %.1f out of %.1f GiB", Double($0.memUsed) / gib, Double($0.memTotal) / gib) } ?? "") {
            Canvas { ctx, size in
                let gap: CGFloat = 2
                let cell = (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
                for i in 0..<(columns * rows) {
                    let x = CGFloat(i % columns) * (cell + gap), y = CGFloat(i / columns) * (cell + gap)
                    let r = Path(roundedRect: CGRect(x: x, y: y, width: cell, height: cell), cornerRadius: 1)
                    ctx.fill(r, with: .color(i < on ? p.accentDim : p.accentFaint))
                }
            }
            .aspectRatio(CGFloat(columns) / CGFloat(rows) * 0.97, contentMode: .fit)
            .padding(.bottom, 10)
            .accessibilityElement()
            .accessibilityLabel("Memory")
            .accessibilityValue(s.map { String(format: "%.1f of %.1f GiB used", Double($0.memUsed) / gib, Double($0.memTotal) / gib) } ?? "no data yet")
            HStack(spacing: 8) {
                Text("SWAP").font(Type.ui(Type.label)).tracking(1).foregroundColor(p.muted)
                Bar(fraction: s.map { $0.swapTotal > 0 ? Double($0.swapUsed) / Double($0.swapTotal) : 0 } ?? 0)
                Text(s.map { String(format: "%.1f GiB", Double($0.swapUsed) / gib) } ?? "- GiB")
                    .font(Type.ui(Type.label)).monospacedDigit().foregroundColor(p.muted)
            }
        }
    }
}

struct BatteryPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel

    var body: some View {
        let p = ui.palette
        let power = stats.snap?.power
        let b = power?.battery
        let level = batteryLevel(b, p)
        let left: String = {
            guard let b else { return "" }
            if b.state == "charging" { return b.minutes.map { "\(Format.hm($0)) to full" } ?? "estimating…" }
            if b.state == "battery" { return b.minutes.map { "\(Format.hm($0)) left" } ?? "estimating…" }
            return ""
        }()
        let detail = b == nil ? "" : [batteryState[b!.state], power?.lowPowerMode == true ? "Low Power Mode" : nil].compactMap { $0 }.joined(separator: " · ")
        Panel(title: b == nil ? "Accessories" : "Battery", detail: detail) {
            if let b {
                HStack(spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(b.percent)").font(Type.ui(26, .light)).monospacedDigit().foregroundColor(level ?? p.text)
                        Text("%").font(Type.ui(Type.body)).foregroundColor(p.muted)
                    }
                    Bar(fraction: Double(b.percent) / 100, height: 6, color: b.state == "charging" ? p.ok : level)
                    Text(left).font(Type.mono(Type.meta)).foregroundColor(p.muted)
                }
                .padding(.top, 2)
                .padding(.bottom, 10)
                Cells {
                    Cell(label: "Health", value: b.healthPct.map { String(format: "%.0f%%", $0) } ?? "--")
                    Gap()
                    Cell(label: "Cycles", value: b.cycles.map(String.init) ?? "--")
                    Gap()
                    Cell(label: "Temp", value: b.tempC.map { String(format: "%.0f°C", $0) } ?? "--")
                    Gap()
                    Cell(label: (b.watts ?? 0) < 0 ? "Draw" : "Charge", value: b.watts.map { w in
                        "\(w > 0 ? "+" : w < 0 ? "−" : "")\(String(format: "%.1f", abs(w))) W"
                    } ?? "--", trailing: true)
                }
                Cells {
                    Cell(label: "Capacity", value: "\(b.capacityMah.map(String.init) ?? "--") / \(b.designMah.map(String.init) ?? "--") mAh", minor: true)
                    Gap()
                    Cell(label: "Adapter", value: b.adapterWatts.map { "\(Int($0)) W" } ?? (b.state == "battery" ? "none" : "--"), minor: true, trailing: true)
                }
                .padding(.bottom, -10)
            }
            ForEach(power?.devices ?? [], id: \.name) { d in
                let c = d.percent <= 10 ? p.danger : d.percent <= 20 ? p.warn : nil
                HStack(spacing: 8) {
                    Text(d.name).font(Type.ui(Type.body)).foregroundColor(p.text).lineLimit(1)
                    Spacer()
                    Bar(fraction: Double(d.percent) / 100, color: c).frame(width: 80)
                    Text("\(d.percent)%").font(Type.mono(Type.meta)).foregroundColor(c ?? p.muted).frame(width: 36, alignment: .trailing)
                }
                .padding(.top, 6)
            }
        }
    }
}

struct ProcessPanel: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var stats: StatsModel
    @State private var notice = ""
    @FocusState private var filterFocused: Bool

    var body: some View {
        let p = ui.palette
        let filtering = !stats.filter.trimmingCharacters(in: .whitespaces).isEmpty
        let shown = stats.matches ?? stats.rows
        let detail = filtering
            ? (stats.matches.map { "\($0.count)\($0.count == 30 ? "+" : "") matching" } ?? "searching…")
            : "by \(stats.sortByMemory ? "memory" : "CPU")"
        Panel(title: filtering ? "Processes" : "Top processes", detail: detail, grow: true) {
            TextField("", text: $stats.filter)
                .accessibilityLabel("Filter processes by name")
                .background(alignment: .leading) {
                    if stats.filter.isEmpty { Text("Filter by name").foregroundColor(p.muted).allowsHitTesting(false) }
                }
                .textFieldStyle(.plain)
                .font(Type.ui(Type.meta))
                .foregroundColor(p.text)
                .focused($filterFocused)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(p.bg)
                .overlay(Rectangle().stroke(filterFocused ? p.accent : p.line, lineWidth: 1))
                .padding(.bottom, 6)
                .onExitCommand { if stats.filter.isEmpty { filterFocused = false } else { stats.filter = "" } }
            HStack(spacing: 0) {
                Text("PID").frame(width: 54, alignment: .leading)
                Text("NAME").frame(maxWidth: .infinity, alignment: .leading)
                sortButton("CPU", memory: false)
                sortButton("MEM", memory: true)
            }
            .font(Type.ui(Type.label)).tracking(1).foregroundColor(p.muted)
            .padding(.bottom, 4)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { proc in
                        ProcessRow(proc: proc) { msg, gone in
                            if gone { stats.removeRow(proc.pid) }
                            notice = msg
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if notice == msg { notice = "" } }
                        }
                    }
                }
            }
            if let m = stats.matches, m.isEmpty {
                Text("No process name contains “\(stats.filter.trimmingCharacters(in: .whitespaces))”.")
                    .font(Type.ui(Type.meta)).foregroundColor(p.muted).padding(.vertical, 6)
            }
            Text(notice).font(Type.ui(Type.meta)).foregroundColor(p.muted).lineLimit(1).frame(minHeight: 16)
        }
    }

    private func sortButton(_ label: String, memory: Bool) -> some View {
        let on = stats.sortByMemory == memory
        return Button { stats.sortByMemory = memory } label: {
            Text(label + (on ? " ▾" : ""))
                .foregroundColor(on ? ui.palette.accent : ui.palette.muted)
                .frame(width: 56, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .help("Sort by \(memory ? "memory" : "CPU")")
    }
}

/// A process: click for Quit, Force Quit (asks first) and Copy PID.
struct ProcessRow: View {
    @EnvironmentObject var ui: UIModel
    let proc: Proc
    let done: (String, Bool) -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        HStack(spacing: 0) {
            Text(verbatim: String(proc.pid)).foregroundColor(p.muted).frame(width: 54, alignment: .leading)
            Text(proc.name).foregroundColor(hover ? p.accent : p.text).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(Int(proc.cpu.rounded()))%").frame(width: 56, alignment: .trailing)
            Text(String(format: "%.1f%%", proc.memPct)).frame(width: 56, alignment: .trailing)
        }
        .font(Type.ui(Type.body))
        .monospacedDigit()
        .foregroundColor(p.text)
        .padding(.vertical, 2)
        .background(hover ? p.accentFaint : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .help("\(proc.name) · \(Format.bytes(proc.mem))\(proc.user.map { " · \($0)" } ?? "")")
        .onTapGesture { ProcessMenu.show(for: proc, done: done) }
    }
}

/// The row's menu, at the pointer.
@MainActor
enum ProcessMenu {
    private final class Item: NSMenuItem {
        var run: () -> Void = {}
        @objc func fire() { run() }
    }

    static func show(for proc: Proc, done: @escaping (String, Bool) -> Void) {
        let menu = NSMenu()
        let head = NSMenuItem(title: "\(proc.name) · \(proc.pid)", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        func add(_ title: String, _ run: @escaping () -> Void) {
            let i = Item(title: title, action: #selector(Item.fire), keyEquivalent: "")
            i.target = i
            i.run = run
            menu.addItem(i)
        }
        add("Quit") { signal(proc, force: false, done: done) }
        add("Force Quit…") {
            let a = NSAlert()
            a.messageText = "Force quit \(proc.name)?"
            a.informativeText = "It ends immediately, without a chance to save."
            a.addButton(withTitle: "Force Quit")
            a.addButton(withTitle: "Cancel")
            if a.runModal() == .alertFirstButtonReturn { signal(proc, force: true, done: done) }
        }
        menu.addItem(.separator())
        add("Copy PID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("\(proc.pid)", forType: .string)
            done("Copied \(proc.pid)", false)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func signal(_ proc: Proc, force: Bool, done: (String, Bool) -> Void) {
        if let err = Core.kill(proc.pid, force: force) {
            done(err, false)
        } else {
            done("\(force ? "Force quit" : "Asked") \(proc.name) \(force ? "" : "to quit")".trimmingCharacters(in: .whitespaces), force)
            // A polite quit can be refused or take a while (a save dialog): the row stays
            // until the process is really gone.
        }
    }
}

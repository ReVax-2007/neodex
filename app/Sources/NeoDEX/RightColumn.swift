// The right column: network, saved and frequent commands, tasks, Claude usage and This Mac.
// Ports of NetworkPanel, CommandsPanel, TaskPanel, ClaudePanel and AboutPanel.svelte.

import SwiftUI

struct RightColumn: View {
    @EnvironmentObject var ui: UIModel
    let side: SideModels

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                if let m = side.net { NetworkPanels(net: m) }
                if let m = side.commands { CommandsPanel(model: m) }
                if ui.shows("tasks") { TasksPanel(model: side.tasks) }
                if let m = side.claude { ClaudePanel(model: m) }
                if let m = side.about { AboutPanel(model: m) }
            }
        }
    }
}

/// A one-line text field in neoDEX's style, with a muted placeholder.
struct PanelField: View {
    @EnvironmentObject var ui: UIModel
    let placeholder: String
    @Binding var text: String
    var mono = false
    var onSubmit: () -> Void = {}
    var onEscape: (() -> Void)?
    /// Bump to give this field the keyboard.
    var focusTick = 0
    @FocusState private var focused: Bool

    var body: some View {
        let p = ui.palette
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(mono ? Type.mono(Type.body) : Type.ui(Type.body))
            .foregroundColor(p.text)
            .focused($focused)
            .accessibilityLabel(placeholder)
            .background(alignment: .leading) {
                if text.isEmpty { Text(placeholder).font(Type.ui(Type.body)).foregroundColor(p.muted).allowsHitTesting(false) }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(p.bg)
            .overlay(Rectangle().stroke(focused ? p.accent : p.lineHi, lineWidth: 1))
            .onSubmit(onSubmit)
            .onExitCommand { if let onEscape { onEscape() } else { focused = false } }
            .onChange(of: focusTick) { _ in focused = true }
    }
}

// MARK: Network

struct NetworkPanels: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var net: NetModel

    private func rate(_ b: Double) -> String { Format.bytes(UInt64(max(0, b))) + "/s" }

    var body: some View {
        let p = ui.palette
        let n = net.net
        Panel(title: "Network status", detail: "Interface: \(n?.interface ?? "--")") {
            Cells {
                Cell(label: "State", value: n.map { $0.online ? "ONLINE" : "OFFLINE" } ?? "--",
                     tint: n.map { $0.online ? nil : p.danger } ?? nil)
                Gap()
                Cell(label: "IPv4", value: n?.ipv4 ?? "--.--.--.--")
                Gap()
                Cell(label: "Ping", value: n?.pingMs.map { String(format: "%.0fms", $0) } ?? "--", trailing: true)
            }
            HStack(alignment: .top) {
                Cell(label: "Public IP", value: n?.publicIp ?? "--", minor: true)
                    .textSelection(.enabled)
                Gap()
                Cell(label: "DNS", value: n.map { $0.dns.isEmpty ? "--" : $0.dns.prefix(2).joined(separator: ", ") } ?? "--",
                     minor: true, trailing: true)
                    .textSelection(.enabled)
            }
        }
        Panel(title: "Network traffic") {
            LineChart(series: [(net.rx, nil), (net.tx, p.warn)], max: net.peak, height: 90)
                .accessibilityLabel(net.rx.isEmpty ? "Network traffic, no data yet"
                    : "Network traffic, \(rate(net.rx.last!)) down, \(rate(net.tx.last!)) up")
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 6) {
                        Rectangle().fill(p.accent).frame(width: 10, height: 2)
                        Text("down")
                        Rectangle().fill(p.warn).frame(width: 10, height: 2).padding(.leading, 4)
                        Text("up")
                    }
                    .font(Type.ui(Type.label)).foregroundColor(p.muted)
                    .offset(y: -22)
                }
            Cells {
                Cell(label: "Down", value: net.rx.last.map(rate) ?? "--")
                Gap()
                Cell(label: "Up", value: net.tx.last.map(rate) ?? "--", tint: p.warn)
                Gap()
                Cell(label: "Total", value: n.map { "\(Format.bytes($0.rxTotal)) / \(Format.bytes($0.txTotal))" } ?? "--",
                     minor: true, trailing: true)
            }
            .padding(.top, 6)
            .padding(.bottom, -10)
        }
    }
}

// MARK: Commands

struct CommandsPanel: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: CommandsModel
    @State private var view = UserDefaults.standard.stringArray(forKey: "savedCommands")?.isEmpty == false ? "saved" : "frequent"
    @State private var filter = ""
    @State private var adding = ""
    @State private var notice = ""

    private struct Row: Identifiable {
        let key: String, label: String, detail: String?, command: String
        var id: String { key }
    }

    private var rows: [Row] {
        let all: [Row]
        switch view {
        case "saved": all = model.saved.map { Row(key: $0, label: $0, detail: nil, command: $0) }
        case "aliases": all = (model.shell?.aliases ?? []).map { Row(key: $0.name, label: $0.name, detail: $0.value, command: $0.name) }
        default: all = (model.shell?.frequent ?? []).map { Row(key: $0.command, label: $0.command, detail: "×\($0.count)", command: $0.command) }
        }
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty || view == "saved" ? all
            : all.filter { $0.label.lowercased().contains(q) || ($0.detail?.lowercased().contains(q) ?? false) }
    }

    private func count(_ v: String) -> Int {
        switch v {
        case "saved": model.saved.count
        case "aliases": model.shell?.aliases.count ?? 0
        default: model.shell?.frequent.count ?? 0
        }
    }

    var body: some View {
        let p = ui.palette
        Panel(title: "Commands") {
            HStack(spacing: 2) {
                ForEach([("saved", "Saved"), ("aliases", "Aliases"), ("frequent", "Most used")], id: \.0) { id, label in
                    let on = view == id
                    Button { view = id } label: {
                        HStack(spacing: 5) {
                            Text(label.uppercased()).tracking(1)
                            Text("\(count(id))").font(Type.mono(Type.label)).opacity(0.8)
                        }
                        .font(Type.ui(Type.label))
                        .foregroundColor(on ? p.accent : p.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3)
                        .background(on ? p.accentFaint : .clear)
                        .overlay(Rectangle().stroke(on ? p.accent : p.line, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.bottom, 6)
            if view == "saved" {
                PanelField(placeholder: "Save a command…", text: $adding, mono: true, onSubmit: {
                    model.save(adding)
                    adding = ""
                })
            } else {
                PanelField(placeholder: "Filter", text: $filter, mono: true, onEscape: { filter = "" })
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { r in commandRow(r) }
                }
            }
            .frame(maxHeight: 196)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 6)
            if rows.isEmpty {
                Text(view == "saved" ? "Save commands here, or ☆ one under Aliases or Most used."
                     : model.loading ? "Reading your shell…"
                     : model.shell == nil ? "Couldn't read your shell."
                     : filter.isEmpty ? "None found." : "No matches.")
                    .font(Type.ui(Type.body)).foregroundColor(p.muted).padding(.top, 4)
            }
            if !notice.isEmpty {
                Text(notice).font(Type.ui(Type.meta)).foregroundColor(p.warn).padding(.top, 4)
            }
        }
        .overlay(alignment: .topTrailing) {
            Button(model.loading ? "reading…" : model.shell?.shell ?? "try again") { model.load() }
                .buttonStyle(.plain)
                .font(Type.ui(Type.meta)).foregroundColor(p.muted)
                .disabled(model.loading)
                .help("Read aliases and history again")
                .padding(.top, 8).padding(.trailing, 12)
        }
    }

    private func commandRow(_ r: Row) -> some View {
        let p = ui.palette
        let saved = model.saved.contains(r.command)
        return HStack(spacing: 4) {
            CommandButton(label: r.label, detail: r.detail) { insert in
                notice = ui.runCommand(r.command, insert) ?? ""
            }
            .help("Run \(r.command) · ⌥-click to type it without running")
            Button(saved ? "★" : "☆") { saved ? model.remove(r.command) : model.save(r.command) }
                .buttonStyle(.plain)
                .font(Type.ui(Type.body))
                .foregroundColor(saved ? p.warn : p.muted)
                .help(saved ? "Remove from Saved" : "Save")
                .accessibilityLabel("\(saved ? "Remove" : "Save") \(r.command)")
        }
        .frame(minHeight: 24)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }
}

/// A command in the list: click runs it, ⌥-click only types it.
private struct CommandButton: View {
    @EnvironmentObject var ui: UIModel
    let label: String
    let detail: String?
    let use: (_ insert: Bool) -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        Button { use(NSEvent.modifierFlags.contains(.option)) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).font(Type.mono(Type.body)).foregroundColor(hover ? p.accent : p.text).lineLimit(1).layoutPriority(1)
                if let detail {
                    Text(detail).font(Type.mono(Type.meta)).foregroundColor(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: Tasks

struct TasksPanel: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: TasksModel
    @State private var newTitle = ""
    @State private var error = ""
    @State private var editing: (id: Int32, title: String, due: String)?

    var body: some View {
        let p = ui.palette
        let open = model.open
        let overdue = open.filter(model.isOverdue).count
        Panel(title: "Tasks") {
            if !model.loadError.isEmpty {
                Text("Couldn't read tasks: \(model.loadError).").font(Type.ui(Type.meta)).foregroundColor(p.danger)
            } else if let list = model.list, !list.exists {
                Text("Run get_it_done once to create the task list.").font(Type.ui(Type.body)).foregroundColor(p.muted)
            } else if model.list != nil {
                PanelField(placeholder: "Add a task, due today", text: $newTitle, onSubmit: {
                    guard !newTitle.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    model.add(newTitle) { e in
                        error = e ?? ""
                        if e == nil { newTitle = "" }
                    }
                })
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(open) { t in row(t) }
                        if open.isEmpty {
                            Text("Nothing open.").font(Type.ui(Type.body)).foregroundColor(p.muted)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                        }
                    }
                }
                .frame(maxHeight: 228)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                if !error.isEmpty {
                    Text(error + ".").font(Type.ui(Type.meta)).foregroundColor(p.danger).padding(.top, 6)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.list?.exists == true {
                (Text(overdue > 0 ? "\(overdue) overdue · " : "").foregroundColor(p.danger)
                    + Text("\(open.count) open").foregroundColor(p.muted))
                    .font(Type.ui(Type.meta))
                    .padding(.top, 8).padding(.trailing, 12)
            }
        }
    }

    @ViewBuilder private func row(_ t: TaskItem) -> some View {
        let p = ui.palette
        HStack(spacing: 6) {
            if let e = editing, e.id == t.id {
                PanelField(placeholder: "Title", text: Binding(get: { editing?.title ?? "" }, set: { editing?.title = $0 }),
                           onSubmit: { save(t) }, onEscape: { editing = nil; error = "" })
                PanelField(placeholder: "Due", text: Binding(get: { editing?.due ?? "" }, set: { editing?.due = $0 }), mono: true,
                           onSubmit: { save(t) }, onEscape: { editing = nil; error = "" })
                    .frame(width: 118)
                    .help("eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM")
            } else {
                Button {
                    model.complete(t) { error = $0 ?? "" }
                } label: {
                    Rectangle().stroke(p.lineHi, lineWidth: 1).frame(width: 12, height: 12).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Mark \(TasksModel.plain(t.title)) done")
                Rectangle()
                    .fill(t.priority == "High" ? p.danger : t.priority == "Medium" ? p.warn : p.lineHi)
                    .frame(width: 2, height: 12)
                    .help("\(t.priority) priority")
                Button { editing = (t.id, t.title, TasksModel.editDue(t)); error = "" } label: {
                    Text(TasksModel.plain(t.title)).font(Type.ui(Type.body)).foregroundColor(p.text).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Edit: \(t.title)")
                let u = model.urgency(t)
                Text(model.relative(t)).font(Type.mono(Type.meta)).monospacedDigit()
                    .foregroundColor(u == "overdue" ? p.danger : u == "soon" ? p.warn : p.muted)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .frame(minHeight: 26)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private func save(_ t: TaskItem) {
        guard let e = editing else { return }
        guard e.title != t.title || e.due != TasksModel.editDue(t) else { editing = nil; return }
        model.update(t, title: e.title, due: e.due) { err in
            if let err { error = err } else { editing = nil; error = "" }
        }
    }
}

// MARK: Claude usage

struct ClaudePanel: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: ClaudeModel

    private func level(_ pct: Double) -> Color? {
        pct >= 90 ? ui.palette.danger : pct >= 75 ? ui.palette.warn : nil
    }

    private func span(_ seconds: Double) -> String {
        let m = max(1, Int((seconds / 60).rounded()))
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    private func resetsIn(_ iso: String?, now: Date) -> String {
        guard let iso, let at = ISO8601DateFormatter.flexible(iso) else { return "" }
        let s = at.timeIntervalSince(now)
        guard s > 0 else { return "resetting…" }
        let m = Int((s / 60).rounded()), h = m / 60, d = h / 24
        let rel = d > 0 ? "\(d)d \(h % 24)h" : h > 0 ? "\(h)h \(m % 60)m" : "\(m)m"
        let when = d > 0 ? at.formatted(.dateTime.weekday(.abbreviated).hour().minute()) : at.formatted(date: .omitted, time: .shortened)
        return "resets in \(rel) · \(when)"
    }

    /// Lead with what failed and how it recovers (the poller retries on every cycle).
    private func problem(_ err: String, _ u: Usage, now: Date) -> String {
        if let r = u.retryAt {
            let at = Date(timeIntervalSince1970: r / 1000)
            let s = at.timeIntervalSince(now)
            return s > 0 ? "\(err). Next try at \(at.formatted(date: .omitted, time: .shortened)) (in \(span(s)))." : "\(err). Trying again now…"
        }
        if err.hasPrefix("Network error") { return "Can't reach Anthropic. Check the connection; neoDEX retries automatically." }
        if err.range(of: "not signed in|credentials", options: [.regularExpression, .caseInsensitive]) != nil {
            return "\(err). Sign in to Claude Code; neoDEX picks it up on the next check."
        }
        if err.range(of: "refresh it|retrying", options: [.regularExpression, .caseInsensitive]) != nil { return "\(err)." }
        return "\(err). neoDEX retries automatically."
    }

    var body: some View {
        let p = ui.palette
        Panel(title: "Claude usage", detail: model.usage?.plan.map { $0.uppercased() + " plan" } ?? "") {
            if let u = model.usage {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    let now = ctx.date
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(u.limits) { l in
                            meter(l.label, l.percent, valueText: "\(Int(l.percent.rounded()))%", note: resetsIn(l.resetsAt, now: now))
                        }
                        if let x = u.extra {
                            let on = x.enabled
                            meter("Extra usage", on ? x.percent ?? 0 : 0,
                                  valueText: on ? x.percent.map { "\(Int($0.rounded()))%" } ?? "on" : "off",
                                  note: on && x.monthlyLimit != nil ? "\(Int(x.usedCredits ?? 0)) of \(Int(x.monthlyLimit!)) credits this month" : "",
                                  bar: on && x.monthlyLimit != nil)
                        }
                        if u.limits.isEmpty && u.error == nil {
                            Text("No limits reported for this account.").font(Type.ui(Type.meta)).foregroundColor(p.muted)
                        }
                        if let err = u.error {
                            Text(problem(err, u, now: now)).font(Type.ui(Type.meta)).foregroundColor(p.warn)
                                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
                        }
                        if let at = u.updatedAt {
                            let ago = max(0, now.timeIntervalSince1970 - at / 1000)
                            Text("\(u.error != nil ? "Showing numbers from" : "Updated") \(ago < 30 ? "just now" : "\(span(ago)) ago")")
                                .font(Type.ui(Type.label)).foregroundColor(p.muted).padding(.top, 2)
                        }
                    }
                }
            } else {
                Text("Reading Claude usage…").font(Type.ui(Type.meta)).foregroundColor(p.muted)
            }
        }
    }

    private func meter(_ label: String, _ pct: Double, valueText: String, note: String, bar: Bool = true) -> some View {
        let p = ui.palette
        let tint = level(pct)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).foregroundColor(p.text)
                Spacer()
                Text(valueText).monospacedDigit().foregroundColor(tint ?? p.accent)
            }
            .font(Type.ui(Type.body))
            if bar {
                Bar(fraction: pct / 100, color: tint)
                    .accessibilityElement()
                    .accessibilityLabel(label)
                    .accessibilityValue("\(Int(pct.rounded()))% used\(note.isEmpty ? "" : ", " + note)")
            }
            if !note.isEmpty {
                Text(note).font(Type.ui(Type.label)).monospacedDigit().foregroundColor(p.muted)
            }
        }
        .padding(.bottom, 10)
    }
}

extension ISO8601DateFormatter {
    /// RFC 3339 with or without fractional seconds.
    static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}

// MARK: This Mac

struct AboutPanel: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var model: AboutModel

    private static let logo = """
           ,
         .'/
     .-""-'-""-.
    /           \\
    |          .'
    |          :
    |          '.
    \\           /
     '._.-""-._.'
    """

    var body: some View {
        let p = ui.palette
        Panel(title: "This Mac") {
            if let a = model.about {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        Text(Self.logo).font(.system(size: 9, design: .monospaced)).lineSpacing(1)
                            .foregroundColor(p.accent).fixedSize().accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            (Text(a.user).fontWeight(.semibold).foregroundColor(p.accent)
                                + Text("@").foregroundColor(p.text)
                                + Text(a.host).fontWeight(.semibold).foregroundColor(p.accent))
                            Rectangle().fill(p.lineHi).frame(height: 1).padding(.vertical, 2)
                            Text(a.os).foregroundColor(p.text).help(a.os)
                            Text(a.kernel).foregroundColor(p.muted).help(a.kernel)
                        }
                        .font(Type.mono(Type.meta))
                        .lineLimit(1)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                        ForEach(Array(rows(a).enumerated()), id: \.offset) { _, kv in
                            GridRow {
                                Text(kv.0).foregroundColor(p.accentDim)
                                Text(kv.1).foregroundColor(p.text).lineLimit(1).truncationMode(.tail).help(kv.1)
                            }
                        }
                    }
                    .font(Type.mono(Type.meta))
                    HStack(spacing: 0) {
                        ForEach(Array([p.muted, p.text, p.accentDim, p.accent, p.ok, p.warn, p.danger].enumerated()), id: \.offset) { _, c in
                            Rectangle().fill(c).frame(height: 8)
                        }
                    }
                    .frame(maxWidth: 168)
                    .accessibilityHidden(true)
                }
            } else {
                Text("Reading system details…").font(Type.ui(Type.body)).foregroundColor(p.muted)
            }
        }
    }

    private func rows(_ a: About) -> [(String, String)] {
        ([("Host", a.model), ("Chip", a.chip), ("GPU", a.gpu), ("Memory", a.memory)]
            + a.displays.enumerated().map { ($0.offset == 0 ? "Display" : "", $0.element) }
            + [("Shell", a.shell), ("Packages", a.packages), ("Terminal", "neoDEX \(a.version)"), ("Theme", ui.theme.name)])
            .filter { !$0.1.isEmpty }
    }
}

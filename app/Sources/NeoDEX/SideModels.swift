// Data for the right column: network, Claude usage, Get It Done tasks, shell commands and
// This Mac, from the shared Rust core. Slow calls run off the main thread.

import AppKit
import CNeodexCore

/// A Rust-owned pointer handed to a background queue (used there only).
private struct Ref: @unchecked Sendable {
    let ptr: OpaquePointer
}

// MARK: Network

struct NetSnapshot: Codable {
    let online: Bool
    let interface: String?
    let ipv4: String?
    let pingMs: Double?
    let rxPerSec: Double
    let txPerSec: Double
    let rxTotal: UInt64
    let txTotal: UInt64
    let publicIp: String?
    let dns: [String]
}

@MainActor
final class NetModel: ObservableObject {
    private static let history = 60
    private static let smooth = 0.4
    private static let floor = 64.0 * 1024

    @Published private(set) var net: NetSnapshot?
    @Published private(set) var rx: [Double] = []
    @Published private(set) var tx: [Double] = []
    /// Chart scale: rises at once, falls slowly, so the chart doesn't keep rescaling.
    @Published private(set) var peak = floor

    private let queue = DispatchQueue(label: "neodex.net")
    private var sampler: Ref?

    init() {
        queue.async { [weak self] in
            let s = neodex_net_sampler_new().map(Ref.init)
            DispatchQueue.main.async {
                self?.sampler = s
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let s = sampler else { return }
        queue.async { [weak self] in
            let snap: NetSnapshot? = Core.decode(neodex_net_sample(s.ptr))
            DispatchQueue.main.async {
                guard let self else { return }
                if let snap { self.update(snap) }
                DispatchQueue.main.asyncAfter(deadline: .now() + Pace.every(2, 5, 30)) { [weak self] in self?.tick() }
            }
        }
    }

    private func update(_ n: NetSnapshot) {
        let r = rx.last.map { $0 + Self.smooth * (n.rxPerSec - $0) } ?? n.rxPerSec
        let t = tx.last.map { $0 + Self.smooth * (n.txPerSec - $0) } ?? n.txPerSec
        net = n
        rx = Array((rx + [r]).suffix(Self.history))
        tx = Array((tx + [t]).suffix(Self.history))
        peak = max(Self.floor, max(r, t) * 1.25, peak * 0.97)
    }
}

// MARK: Claude usage

struct UsageLimit: Codable, Identifiable {
    let key: String
    let label: String
    let percent: Double
    let resetsAt: String?
    var id: String { key }
}

struct ExtraUsage: Codable {
    let enabled: Bool
    let usedCredits: Double?
    let monthlyLimit: Double?
    let percent: Double?
}

struct Usage: Codable {
    let plan: String?
    let limits: [UsageLimit]
    let extra: ExtraUsage?
    /// ms since the epoch of the last good fetch.
    let updatedAt: Double?
    let error: String?
    /// ms since the epoch: the next try while rate limited.
    let retryAt: Double?
}

private struct Poll: Codable {
    let usage: Usage
    let holdMs: Double?
}

/// Polls every 60 s in front, 3 min behind other apps, 10 min hidden; while rate limited,
/// as long as Anthropic asks. The token is read and used inside the Rust core only.
@MainActor
final class ClaudeModel: ObservableObject {
    @Published private(set) var usage: Usage?
    private let queue = DispatchQueue(label: "neodex.claude")
    private let poller = Ref(ptr: neodex_claude_poller_new())

    init() { tick() }

    private func tick() {
        let p = poller
        queue.async { [weak self] in
            let r: Poll? = Core.decode(neodex_claude_poll(p.ptr))
            DispatchQueue.main.async {
                guard let self else { return }
                if let r { self.usage = r.usage }
                let wait = r?.holdMs.map { $0 / 1000 } ?? Pace.every(60, 180, 600)
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.tick() }
            }
        }
    }
}

// MARK: Get It Done tasks

struct TaskItem: Codable, Identifiable {
    let id: Int32
    let title: String
    let body: String
    let priority: String
    /// Local time, `YYYY-MM-DDTHH:MM:SS`.
    let due: String
    let completed: Bool
    let tags: [String]
    let contexts: [String]
}

struct TaskList: Codable {
    let exists: Bool
    let path: String
    let tasks: [TaskItem]
    let deleted: Int
}

struct TaskError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

private struct CoreResult<T: Codable>: Codable {
    let ok: T?
    let error: String?
}

/// Get It Done's list, shared with its own app: reloaded whenever the database changes.
@MainActor
final class TasksModel: ObservableObject {
    @Published private(set) var list: TaskList?
    @Published private(set) var loadError = ""
    @Published private(set) var now = Date()
    private let queue = DispatchQueue(label: "neodex.tasks")
    private var stamp: [UInt64?]?

    init() { watch() }

    var open: [TaskItem] {
        (list?.tasks ?? []).filter { !$0.completed }.sorted { a, b in
            let (x, y) = (Self.date(a.due) ?? .distantFuture, Self.date(b.due) ?? .distantFuture)
            return x != y ? x < y : a.id < b.id
        }
    }

    /// Look for writes (either app's) 2 s in front, 5 s behind, 30 s hidden.
    private func watch() {
        queue.async { [weak self] in
            let s: [UInt64?]? = Core.decode(neodex_tasks_stamp())
            DispatchQueue.main.async {
                guard let self else { return }
                self.now = Date()
                if s == nil || s! != (self.stamp ?? []) || self.list == nil {
                    self.stamp = s
                    self.reload()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Pace.every(2, 5, 30)) { [weak self] in self?.watch() }
            }
        }
    }

    func reload() {
        queue.async { [weak self] in
            let r: CoreResult<TaskList>? = Core.decode(neodex_tasks_list())
            DispatchQueue.main.async {
                guard let self else { return }
                if let l = r?.ok {
                    self.list = l
                    self.loadError = ""
                } else {
                    self.loadError = r?.error ?? "unreadable answer"
                }
            }
        }
    }

    /// Run a change, then reload. `done` gets nil, or the error.
    private func change(_ call: @escaping @Sendable () -> UnsafeMutablePointer<CChar>?, done: @escaping (String?) -> Void) {
        queue.async { [weak self] in
            let r: CoreResult<Bool?>? = Core.decode(call())
            DispatchQueue.main.async {
                done(r == nil ? "unreadable answer" : r!.error)
                self?.reload()
            }
        }
    }

    func add(_ title: String, done: @escaping (String?) -> Void) {
        change({ neodex_task_add(title, "", "Medium", "") }, done: done)
    }

    func complete(_ t: TaskItem, done: @escaping (String?) -> Void) {
        let id = t.id
        change({ neodex_task_set_completed(id, true) }, done: done)
    }

    func update(_ t: TaskItem, title: String, due: String, done: @escaping (String?) -> Void) {
        update(t, title: title, body: t.body, priority: t.priority, due: due, done: done)
    }

    func update(_ t: TaskItem, title: String, body: String, priority: String, due: String, done: @escaping (String?) -> Void) {
        let id = t.id
        change({ neodex_task_update(id, title, body, priority, due) }, done: done)
    }

    func add(_ title: String, priority: String, due: String, done: @escaping (String?) -> Void) {
        change({ neodex_task_add(title, "", priority, due) }, done: done)
    }

    func setCompleted(_ t: TaskItem, _ completed: Bool, done: @escaping (String?) -> Void) {
        let id = t.id
        change({ neodex_task_set_completed(id, completed) }, done: done)
    }

    /// To Get It Done's bin; `undoDelete` brings back the latest.
    func delete(_ t: TaskItem, done: @escaping (String?) -> Void) {
        let id = t.id
        change({ neodex_task_delete(id) }, done: done)
    }

    /// `done` gets the restored task's id (nil: the bin was empty) or an error.
    func undoDelete(done: @escaping (Result<Int32?, Error>) -> Void) {
        queue.async { [weak self] in
            let r: CoreResult<Int32?>? = Core.decode(neodex_task_undo_delete())
            DispatchQueue.main.async {
                if let e = r?.error ?? (r == nil ? "unreadable answer" : nil) { done(.failure(TaskError(message: e))) } else { done(.success(r!.ok ?? nil)) }
                self?.reload()
            }
        }
    }

    // MARK: Dates, as the web app shows them

    /// Built once: sorting calls this for every comparison. (DateFormatter is thread-safe.)
    nonisolated private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f
    }()

    nonisolated static func date(_ s: String) -> Date? { parser.date(from: s) }

    /// `YYYY-MM-DD HH:MM`, for the edit field.
    static func editDue(_ t: TaskItem) -> String {
        String(t.due.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }

    func isOverdue(_ t: TaskItem) -> Bool { !t.completed && (Self.date(t.due).map { $0 < now } ?? false) }

    /// "overdue", "soon" (within a day) or "".
    func urgency(_ t: TaskItem) -> String {
        guard let d = Self.date(t.due), !t.completed else { return "" }
        return d < now ? "overdue" : d.timeIntervalSince(now) < 86_400 ? "soon" : ""
    }

    func relative(_ t: TaskItem) -> String {
        guard let at = Self.date(t.due) else { return t.due }
        let s = at.timeIntervalSince(now)
        func span(_ s: Double) -> String {
            let m = Int((abs(s) / 60).rounded()), h = Int((Double(m) / 60).rounded()), d = Int((Double(h) / 24).rounded())
            return m < 60 ? "\(m)m" : h < 48 ? "\(h)h" : "\(d)d"
        }
        if s < 0 { return "\(span(s)) overdue" }
        let endOfToday = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 - 0.001)
        if at <= endOfToday {
            return s < 3600 ? "in \(span(s))" : "today " + at.formatted(date: .omitted, time: .shortened)
        }
        return s < 7 * 86_400
            ? at.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            : at.formatted(.dateTime.day().month(.abbreviated))
    }

    /// Title without #tag / @context words.
    static func plain(_ title: String) -> String {
        let words: [String] = title.split(whereSeparator: \.isWhitespace).map(String.init).filter { w in
            guard w.count > 1, w.first == "#" || w.first == "@", let c = w.dropFirst().first else { return true }
            return !(c.isLetter || c.isNumber || c == "_")
        }
        return words.isEmpty ? title : words.joined(separator: " ")
    }
}

// MARK: Shell commands

struct ShellAlias: Codable {
    let name: String
    let value: String
}

struct FrequentCommand: Codable {
    let command: String
    let count: Int
}

struct ShellCommands: Codable {
    let shell: String
    let aliases: [ShellAlias]
    let frequent: [FrequentCommand]
}

@MainActor
final class CommandsModel: ObservableObject {
    private static let savedKey = "savedCommands"
    @Published private(set) var saved: [String] = UserDefaults.standard.stringArray(forKey: savedKey) ?? []
    @Published private(set) var shell: ShellCommands?
    @Published private(set) var loading = false

    init() { load() }

    /// Asks your shell (it loads your rc files, about a second); again on refresh.
    func load(ifNeeded: Bool = false) {
        guard !loading, !(ifNeeded && shell != nil) else { return }
        loading = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let s: ShellCommands? = Core.decode(neodex_shell_commands())
            DispatchQueue.main.async {
                self?.shell = s
                self?.loading = false
            }
        }
    }

    func save(_ command: String) {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty, !saved.contains(c) else { return }
        saved.append(c)
        UserDefaults.standard.set(saved, forKey: Self.savedKey)
    }

    func remove(_ command: String) {
        saved.removeAll { $0 == command }
        UserDefaults.standard.set(saved, forKey: Self.savedKey)
    }
}

// MARK: This Mac

struct About: Codable {
    let user: String
    let host: String
    let os: String
    let kernel: String
    let model: String
    let chip: String
    let gpu: String
    let memory: String
    let displays: [String]
    let shell: String
    let packages: String
    let version: String
}

@MainActor
final class AboutModel: ObservableObject {
    @Published private(set) var about: About?

    init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let a: About? = Core.decode(neodex_about(version))
            DispatchQueue.main.async { self?.about = a }
        }
    }
}

/// The right column's data, for the panels that are shown (hidden ones never poll).
@MainActor
final class SideModels {
    let net: NetModel?
    let claude: ClaudeModel?
    /// Always: the TASKS tab uses it even when the panel is hidden.
    let tasks = TasksModel()
    let commands: CommandsModel?
    let about: AboutModel?

    init(_ ui: UIModel) {
        net = ui.shows("network") ? NetModel() : nil
        claude = ui.shows("claude") ? ClaudeModel() : nil
        commands = ui.shows("commands") ? CommandsModel() : nil
        about = ui.shows("this-mac") ? AboutModel() : nil
    }
}

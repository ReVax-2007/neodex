// The TASKS tab: Get It Done's whole list with filters, labels, search, a detail editor and
// Get It Done's keys (j k space a e p d u /). A port of TasksView.svelte.

import AppKit
import SwiftUI

enum TaskFilter: String, CaseIterable {
    case active = "Open", today = "Due today", overdue = "Overdue", done = "Done", all = "All"
}

/// The tab's state, kept outside the view so the window's key handler can drive it.
@MainActor
final class TasksPage: ObservableObject {
    let model: TasksModel

    @Published var filter = TaskFilter.active
    @Published var query = ""
    /// "#tag" or "@context".
    @Published var label: String?
    @Published private(set) var selectedId: Int32?
    @Published var draft = Draft()
    @Published var editError = ""
    @Published var notice: (text: String, undo: Bool)?
    @Published var adding = (title: "", due: "", priority: "Medium", error: "")
    @Published var busy = false
    /// Bumped to put the keyboard in a field.
    @Published var focusAdd = 0
    @Published var focusSearch = 0
    @Published var focusTitle = 0

    struct Draft: Equatable {
        var title = "", body = "", priority = "Medium", due = ""
    }

    init(model: TasksModel) { self.model = model }

    var tasks: [TaskItem] { model.list?.tasks ?? [] }
    var selected: TaskItem? { tasks.first { $0.id == selectedId } }

    func isToday(_ t: TaskItem) -> Bool {
        guard !t.completed, let d = TasksModel.date(t.due) else { return false }
        let end = Calendar.current.startOfDay(for: model.now).addingTimeInterval(86_400 - 0.001)
        return d >= model.now && d <= end
    }

    func count(_ f: TaskFilter) -> Int { tasks.filter { matches($0, f) }.count }

    private func matches(_ t: TaskItem, _ f: TaskFilter) -> Bool {
        switch f {
        case .all: return true
        case .done: return t.completed
        case .today: return isToday(t)
        case .overdue: return model.isOverdue(t)
        case .active: return !t.completed
        }
    }

    /// Labels on open tasks, most used first.
    var labels: [(String, Int)] {
        var n: [String: Int] = [:]
        for t in tasks where !t.completed {
            for l in t.tags.map({ "#" + $0 }) + t.contexts.map({ "@" + $0 }) { n[l, default: 0] += 1 }
        }
        return n.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var shown: [TaskItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return tasks
            .filter { matches($0, filter) }
            .filter { t in label.map { ($0.first == "#" ? t.tags : t.contexts).contains(String($0.dropFirst())) } ?? true }
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.body.lowercased().contains(q) }
            .sorted { a, b in
                if a.completed != b.completed { return !a.completed }
                let (x, y) = (TasksModel.date(a.due) ?? .distantFuture, TasksModel.date(b.due) ?? .distantFuture)
                return x != y ? x < y : a.id < b.id
            }
    }

    var dirty: Bool {
        guard let s = selected else { return false }
        return draft != Draft(title: s.title, body: s.body, priority: s.priority, due: TasksModel.editDue(s))
    }

    /// After a reload: drop a selection that's gone; refresh the draft unless it has edits.
    func listChanged() {
        guard let id = selectedId else { return }
        guard let s = tasks.first(where: { $0.id == id }) else { selectedId = nil; return }
        // Just saved counts as clean: the core normalises what it stores ("friday" becomes a
        // date), so the draft won't equal the stored task even though nothing is unsaved.
        if !showsDirty { resetDraft(s) }
    }

    func resetDraft(_ t: TaskItem) {
        draft = Draft(title: t.title, body: t.body, priority: t.priority, due: TasksModel.editDue(t))
        savedDraft = nil
        editError = ""
    }

    func select(_ id: Int32?) {
        guard id != selectedId else { return }
        if showsDirty {
            // Keep the edits on screen if they can't be saved.
            return save { [weak self] ok in if ok { self?.select(id) } }
        }
        selectedId = id
        if let t = selected { resetDraft(t) }
    }

    func save(then: ((Bool) -> Void)? = nil) {
        guard let s = selected, showsDirty else { then?(true); return }
        let d = draft
        model.update(s, title: d.title, body: d.body, priority: d.priority, due: d.due) { [weak self] e in
            guard let self else { return }
            self.editError = e ?? ""
            if e == nil {
                // The reload that follows brings the saved task; show it as saved meanwhile.
                // Typing done while it saved stays (and is still unsaved).
                self.savedDraft = d
            }
            then?(e == nil)
        }
    }

    /// What was just saved, until the reload shows it (so the draft doesn't look edited).
    private var savedDraft: Draft?
    var showsDirty: Bool { dirty && draft != savedDraft }

    func add() {
        guard !busy, !adding.title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        model.add(adding.title, priority: adding.priority, due: adding.due) { [weak self] e in
            guard let self else { return }
            self.busy = false
            self.adding.error = e ?? ""
            if e == nil {
                self.adding.title = ""
                self.adding.due = ""
                if self.filter == .done { self.filter = .active }
            }
        }
    }

    func toggle(_ t: TaskItem) {
        model.setCompleted(t, !t.completed) { [weak self] e in self?.notice = e.map { ($0, false) } }
    }

    func cyclePriority(_ t: TaskItem) {
        let next = t.priority == "High" ? "Low" : t.priority == "Low" ? "Medium" : "High"
        if t.id == selectedId { draft.priority = next; return }
        model.update(t, title: t.title, body: t.body, priority: next, due: TasksModel.editDue(t)) { [weak self] e in
            if let e { self?.notice = (e, false) }
        }
    }

    func remove(_ t: TaskItem) {
        let list = shown
        let i = list.firstIndex { $0.id == t.id }
        model.delete(t) { [weak self] e in
            guard let self else { return }
            if let e { self.notice = (e, false); return }
            self.notice = ("Moved \"\(TasksModel.plain(t.title))\" to the bin.", true)
            if self.selectedId == t.id {
                self.selectedId = nil
                if let i, let next = list[safe: i + 1] ?? list[safe: i - 1], next.id != t.id { self.select(next.id) }
            }
        }
    }

    func undo() {
        model.undoDelete { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let id?):
                self.notice = nil
                self.pendingSelect = id
            case .success(nil): self.notice = ("The bin is empty.", false)
            case .failure(let e): self.notice = ("\(e)", false)
            }
        }
    }

    /// A restored task to select once the reload brings it back.
    var pendingSelect: Int32?

    func move(_ by: Int) {
        let list = shown
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == selectedId }
        let next = list[max(0, min(list.count - 1, i.map { $0 + by } ?? 0))]
        select(next.id)
    }

    /// Get It Done's keys while no field has the keyboard. True when the key was ours.
    func handle(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.shift, .function, .numericPad])
        if mods == .command, e.charactersIgnoringModifiers == "s" { save(); return true }
        guard mods.isEmpty else { return false }
        let t = selected
        switch (e.keyCode, e.charactersIgnoringModifiers ?? "") {
        case (125, _), (_, "j"): move(1)
        case (126, _), (_, "k"): move(-1)
        case (_, "a"), (_, "n"): focusAdd += 1
        case (_, "/"): focusSearch += 1
        case (36, _), (76, _), (_, "e"): if t != nil { focusTitle += 1 }
        case (49, _): if let t { toggle(t) }
        case (_, "p"): if let t { cyclePriority(t) }
        case (_, "d"): if let t { remove(t) }
        case (_, "u"): undo()
        case (53, _):
            if label != nil || !query.isEmpty { label = nil; query = "" } else { select(nil) }
        default: return false
        }
        return true
    }

    static let absolute: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM j:mm")
        return f
    }()

    func absolute(_ t: TaskItem) -> String { TasksModel.date(t.due).map { Self.absolute.string(from: $0) } ?? t.due }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

// MARK: Views

struct TasksTabButton: View {
    @EnvironmentObject var ui: UIModel
    @EnvironmentObject var files: OpenFiles
    @ObservedObject var model: TasksModel
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        let overdue = model.open.filter(model.isOverdue).count
        let active = files.tasksShown
        HStack(spacing: 6) {
            Text("TASKS").tracking(1.2)
            if overdue > 0 {
                Text(verbatim: "\(overdue)").font(Type.mono(Type.label)).foregroundColor(p.bg)
                    .padding(.horizontal, 4).background(p.danger)
            }
        }
        .font(Type.ui(Type.meta))
        .foregroundColor(active ? p.accent : hover ? p.text : p.muted)
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .background(active ? p.accentFaint : .clear)
        .overlay(alignment: .bottom) { if active { Rectangle().fill(p.accent).frame(height: 2) } }
        .overlay(alignment: .trailing) { Rectangle().fill(p.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { files.tasksShown = true }
        .onHover { hover = $0 }
        .help(overdue > 0 ? "Tasks · \(overdue) overdue" : "Tasks")
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(overdue > 0 ? "Tasks, \(overdue) overdue" : "Tasks")
    }
}

struct TasksView: View {
    @EnvironmentObject var ui: UIModel
    @ObservedObject var page: TasksPage
    @ObservedObject var model: TasksModel
    let runGetItDone: () -> Bool

    var body: some View {
        let p = ui.palette
        VStack(alignment: .leading, spacing: 8) {
            if !model.loadError.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Couldn't read tasks: \(model.loadError).").foregroundColor(p.danger)
                    TaskButton(title: "Try again") { model.reload() }
                }
                .padding(16)
            } else if let list = model.list, !list.exists {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Get It Done hasn't created its task list yet.")
                    Text("Run it once and neoDEX will use the same tasks.").foregroundColor(p.muted)
                    TaskButton(title: "Run get_it_done in the terminal", primary: true) {
                        if !runGetItDone() { page.notice = ("The terminal is busy. Quit the running program, then run get_it_done.", false) }
                    }
                    .padding(.top, 4)
                    if let n = page.notice { Text(n.text).foregroundColor(p.danger) }
                }
                .padding(16)
            } else if let list = model.list {
                addRow
                if !page.adding.error.isEmpty { Text(page.adding.error + ".").foregroundColor(p.danger) }
                filters
                let labels = page.labels
                if !labels.isEmpty { labelChips(labels) }
                HStack(alignment: .top, spacing: 12) {
                    taskList
                    detail.frame(width: 340)
                }
                .frame(maxHeight: .infinity)
                footer(list)
            }
        }
        .font(Type.ui(Type.body))
        .foregroundColor(p.text)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(p.bg)
        .onChange(of: model.list?.tasks.map(\.id)) { ids in
            if let id = page.pendingSelect, ids?.contains(id) == true { page.pendingSelect = nil; page.select(id) }
        }
        .onReceive(model.$list) { _ in DispatchQueue.main.async { page.listChanged() } }
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            PanelField(placeholder: "New task (a): use #tag and @context", text: $page.adding.title,
                       onSubmit: page.add, focusTick: page.focusAdd)
            PanelField(placeholder: "due: eod", text: $page.adding.due, mono: true, onSubmit: page.add)
                .frame(width: 120)
                .help("eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM")
            PriorityPicker(value: $page.adding.priority)
            TaskButton(title: "Add", primary: true, disabled: page.busy || page.adding.title.trimmingCharacters(in: .whitespaces).isEmpty, action: page.add)
        }
    }

    private var filters: some View {
        let p = ui.palette
        return HStack(spacing: 4) {
            ForEach(TaskFilter.allCases, id: \.self) { f in
                let on = page.filter == f
                let n = page.count(f)
                Button { page.filter = f } label: {
                    HStack(spacing: 6) {
                        Text(f.rawValue)
                        Text(verbatim: "\(n)").font(Type.mono(Type.meta)).monospacedDigit()
                            .foregroundColor(f == .overdue && n > 0 ? p.danger : nil)
                    }
                    .foregroundColor(on ? p.accent : p.muted)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(on ? p.accentFaint : .clear)
                    .overlay(Rectangle().stroke(on ? p.lineHi : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 8)
            PanelField(placeholder: "Search (/)", text: $page.query, focusTick: page.focusSearch).frame(width: 200)
        }
    }

    private func labelChips(_ labels: [(String, Int)]) -> some View {
        let p = ui.palette
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(labels, id: \.0) { l, n in
                    let on = page.label == l
                    Button { page.label = on ? nil : l } label: {
                        HStack(spacing: 6) {
                            Text(l)
                            Text(verbatim: "\(n)").foregroundColor(p.muted)
                        }
                        .font(Type.mono(Type.meta))
                        .foregroundColor(on ? p.accent : l.first == "@" ? p.text : p.accentDim)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(on ? p.accentFaint : .clear)
                        .overlay(Rectangle().stroke(on ? p.accent : p.line, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var taskList: some View {
        let p = ui.palette
        let shown = page.shown
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { t in row(t).id(t.id) }
                    if shown.isEmpty {
                        Text(page.tasks.isEmpty ? "No tasks yet. Add one above." : "No tasks match.")
                            .foregroundColor(p.muted).padding(.horizontal, 8).padding(.vertical, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
            .onChange(of: page.selectedId) { id in
                if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ t: TaskItem) -> some View {
        let p = ui.palette
        let sel = t.id == page.selectedId
        let urgency = model.urgency(t)
        return HStack(spacing: 8) {
            Button { page.toggle(t) } label: {
                Rectangle().fill(t.completed ? p.accent : .clear)
                    .overlay(Rectangle().stroke(t.completed ? p.accent : p.lineHi, lineWidth: 1))
                    .padding(t.completed ? 0 : 0)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(t.completed ? "Mark not done" : "Mark done")
            HStack(spacing: 8) {
                Rectangle()
                    .fill(t.priority == "High" ? p.danger : t.priority == "Medium" ? p.warn : p.lineHi)
                    .frame(width: 3, height: 14)
                    .help("\(t.priority) priority")
                Text(TasksModel.plain(t.title)).lineLimit(1)
                    .foregroundColor(t.completed ? p.muted : p.text)
                    .strikethrough(t.completed, color: p.muted)
                ForEach(t.tags, id: \.self) { Text("#" + $0).font(Type.mono(Type.meta)).foregroundColor(p.accentDim).lineLimit(1) }
                ForEach(t.contexts, id: \.self) { Text("@" + $0).font(Type.mono(Type.meta)).foregroundColor(p.muted).lineLimit(1) }
                if !t.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Image(systemName: "doc.text").font(.system(size: 10)).foregroundColor(p.muted).help("Has notes")
                }
                Spacer(minLength: 8)
                Text(model.relative(t)).font(Type.mono(Type.meta)).monospacedDigit().lineLimit(1)
                    .foregroundColor(urgency == "overdue" ? p.danger : urgency == "soon" ? p.warn : p.muted)
                    .help(page.absolute(t))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .onTapGesture { page.select(t.id) }
        }
        .padding(.horizontal, 8)
        .background(sel ? p.accentFaint : .clear)
        .overlay(alignment: .leading) { if sel { Rectangle().fill(p.accent).frame(width: 2) } }
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(sel ? .isSelected : [])
    }

    @ViewBuilder private var detail: some View {
        let p = ui.palette
        VStack(alignment: .leading, spacing: 10) {
            if let s = page.selected {
                fieldLabel("Title")
                PanelField(placeholder: "Title", text: $page.draft.title, onSubmit: { page.save() }, focusTick: page.focusTitle)
                    .padding(.top, -6)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("Due")
                        PanelField(placeholder: "eod", text: $page.draft.due, mono: true, onSubmit: { page.save() })
                            .help("eod · eow · eom · friday · tomorrow · YYYY-MM-DD HH:MM")
                    }
                    PriorityPicker(value: $page.draft.priority)
                }
                let u = model.urgency(s)
                (Text(model.relative(s)).foregroundColor(u == "overdue" ? p.danger : u == "soon" ? p.warn : p.muted)
                    + Text(" · " + page.absolute(s)).foregroundColor(p.muted))
                    .font(Type.mono(Type.meta))
                fieldLabel("Notes")
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $page.draft.body)
                        .font(Type.ui(Type.body))
                        .scrollContentBackground(.hidden)
                        .padding(4)
                    if page.draft.body.isEmpty {
                        Text("Details, links, checklists. #tags and @contexts work here too.")
                            .foregroundColor(p.muted).padding(.horizontal, 9).padding(.vertical, 4).allowsHitTesting(false)
                    }
                }
                .background(p.bg)
                .overlay(Rectangle().stroke(p.lineHi, lineWidth: 1))
                .padding(.top, -6)
                .frame(maxHeight: .infinity)
                if !page.editError.isEmpty { Text(page.editError + ".").foregroundColor(p.danger) }
                HStack(spacing: 8) {
                    TaskButton(title: s.completed ? "Mark not done" : "Mark done") { page.toggle(s) }
                    TaskButton(title: "Move to bin", danger: true) { page.remove(s) }
                    Spacer(minLength: 0)
                    if page.showsDirty { TaskButton(title: "Revert") { page.resetDraft(s) } }
                    TaskButton(title: "Save ⌘S", primary: true, disabled: !page.showsDirty) { page.save() }
                }
            } else {
                Text("Select a task to see its notes and edit it.").foregroundColor(p.muted)
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach([("j k", "move"), ("space", "done / not done"), ("a", "add"), ("e", "edit"),
                             ("p", "priority"), ("d", "move to bin"), ("u", "restore last deleted"), ("/", "search")], id: \.0) { k, v in
                        GridRow {
                            Text(k).font(Type.mono(Type.meta)).foregroundColor(p.accent)
                            Text(v).font(Type.ui(Type.meta)).foregroundColor(p.muted)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(p.panel)
        .overlay(alignment: .top) { Rectangle().fill(p.lineHi).frame(height: 1) }
    }

    private func fieldLabel(_ s: String) -> some View {
        Text(s.uppercased()).font(Type.ui(Type.label)).tracking(1.4).foregroundColor(ui.palette.muted)
    }

    private func footer(_ list: TaskList) -> some View {
        let p = ui.palette
        return HStack(spacing: 10) {
            if let n = page.notice {
                Text(n.text).foregroundColor(n.undo ? p.text : p.danger).lineLimit(1)
                if n.undo {
                    Button { page.undo() } label: {
                        (Text("Undo ").foregroundColor(p.accent) + Text("u").font(Type.mono(Type.label)).foregroundColor(p.muted))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Text("Shared with Get It Done · \(list.deleted) in bin").foregroundColor(p.muted)
            }
            Spacer(minLength: 12)
            Text(list.path).font(Type.mono(Type.meta)).foregroundColor(p.muted).lineLimit(1).truncationMode(.head)
                .textSelection(.enabled)
        }
        .font(Type.ui(Type.meta))
    }
}

private struct PriorityPicker: View {
    @EnvironmentObject var ui: UIModel
    @Binding var value: String

    var body: some View {
        let p = ui.palette
        HStack(spacing: -1) {
            ForEach(["High", "Medium", "Low"], id: \.self) { v in
                let on = value == v
                let tint = v == "High" ? p.danger : v == "Medium" ? p.warn : p.accent
                Button { value = v } label: {
                    Text(v).font(Type.ui(Type.body))
                        .foregroundColor(on ? (v == "Low" ? p.text : tint) : p.muted)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .overlay(Rectangle().stroke(on ? tint : p.lineHi, lineWidth: 1))
                        .zIndex(on ? 1 : 0)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .zIndex(on ? 1 : 0)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Priority")
    }
}

private struct TaskButton: View {
    @EnvironmentObject var ui: UIModel
    let title: String
    var primary = false
    var danger = false
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let p = ui.palette
        let lit = hover && !disabled
        Button(action: action) {
            Text(title).font(Type.ui(Type.body)).lineLimit(1)
                .foregroundColor(primary ? p.bg : lit && danger ? p.danger : p.text)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(primary ? p.accent.opacity(lit ? 0.9 : 1) : .clear)
                .overlay(Rectangle().stroke(primary ? p.accent : lit ? (danger ? p.danger : p.accent) : p.lineHi, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .onHover { hover = $0 }
    }
}

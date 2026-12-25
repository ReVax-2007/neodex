// The app: one window showing a neodexd workspace (tabs, splits, floating panes) with
// neoDEX's panels around it. Quitting leaves every shell running; opening neoDEX again
// picks them up.

import AppKit
import Combine
import GhosttyKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, PaneDelegate {
    /// The workspace this app shows ($NEODEX_WORKSPACE, else "main").
    /// NEODEX_WORKSPACE picks it for one run; otherwise the last one switched to.
    private static let pinnedWorkspace = ProcessInfo.processInfo.environment["NEODEX_WORKSPACE"]
    private(set) var name = pinnedWorkspace ?? UserDefaults.standard.string(forKey: "workspace") ?? "main" {
        didSet {
            ui.workspace = name
            if Self.pinnedWorkspace == nil { UserDefaults.standard.set(name, forKey: "workspace") }
        }
    }
    let sessions = SessionsModel()
    let ui = UIModel()
    let places = Places()
    let approvals = ApprovalsModel()
    let search = SearchModel()
    let remote = RemoteBrowser()
    private lazy var files = OpenFiles(ui: ui)
    private var tasksPage: TasksPage!
    private var watchers: Set<AnyCancellable> = []
    private var side: SideModels!
    private(set) var stats: StatsModel!
    private var daemon: Daemon!
    private var ws: Workspace?
    private var panes: [UInt32: PaneView] = [:]
    private var tabs: [TabController] = []
    private var main: MainWindow!
    private var showFloating = true
    /// Folders opened (by `neodex DIR` or a drop on the Dock icon) before the workspace was ready.
    private var pendingDirs: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        guard Engine.start(delegate: self, config: ui.engineConfig) else {
            fail("Ghostty's engine didn't start.")
            return
        }
        stats = StatsModel()
        side = SideModels(ui)
        tasksPage = TasksPage(model: side.tasks)
        main = MainWindow(ui: ui, stats: stats, side: side, places: places, approvals: approvals, files: files, tasks: tasksPage, sessions: sessions, search: search, remote: remote)
        ui.workspace = name
        wireSessions()
        PaneView.peers = { [weak self] p in self?.peers(of: p) ?? [] }
        ui.stopTypingIntoAll = { [weak self] in self?.typingInto = []; self?.updateTypingInto() }
        remote.edit = { [weak self] in self?.openRemote($0) }
        search.focus = { [weak self] p in self?.main.window.makeFirstResponder(p) }
        // A file tab takes the keyboard from the terminal it covers; closing it gives it back.
        // The TASKS tab takes it too, for Get It Done's keys.
        files.$active.combineLatest(files.$tasksShown).map { $0 != nil || $1 }.removeDuplicates().dropFirst().sink { [weak self] covered in
            DispatchQueue.main.async { self?.focusForActiveTab(showingFile: covered) }
        }.store(in: &watchers)
        approvals.start()
        SSHHosts.refreshTailscale()
        // The popup owns Esc and ⌘↩ while it's up, whichever view has the keyboard.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            // Not a dialog's keys.
            guard let self, e.window === self.main.window else { return e }
            if self.approvals.handle(e) { return nil }
            // Get It Done's keys on the TASKS tab, unless a field is being typed in.
            if self.files.tasksShown, self.ui.paletteItems == nil, !(self.main.window.firstResponder is NSText),
               self.tasksPage.handle(e) { return nil }
            return e
        }
        ui.selectTab = { [weak self] i in self?.selectTab(i) }
        ui.newTab = { [weak self] in self?.newTab(from: nil) }
        ui.newTabIn = { [weak self] dir in self?.newTab(in: dir) }
        ui.openPalette = { [weak self] in self?.openPalette() }
        ui.closePalette = { [weak self] in self?.closePalette() }
        ui.closeTab = { [weak self] i in self?.closeTab(at: i) }
        ui.moveTab = { [weak self] from, to in self?.moveTab(from, to) }
        ui.renameTab = { [weak self] i in self?.renameTab(i) }
        ui.colorTab = { [weak self] i, c in self?.change { w in if w.tabs.indices.contains(i) { w.tabs[i].color = c } } }
        ui.themeChanged = { [weak self] t in self?.themeChanged(t) }
        ui.runCommand = { [weak self] line, insert in
            guard let self else { return "No terminal" }
            return self.run(line, insert: insert)
        }
        do {
            daemon = try Daemon()
            ws = try openWorkspace(name)
            main.window.makeKeyAndOrderFront(nil)
            render()
            pendingDirs.forEach(newTab(in:))
            pendingDirs = []
        } catch {
            fail("\(error)")
        }
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: main.window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.focusMaybeChanged() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// `neodex DIR` (`open -a neoDEX DIR`) or a folder dropped on the Dock icon: a tab there.
    func application(_ application: NSApplication, open urls: [URL]) {
        let dirs = urls.map(\.path).filter { p in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &isDir) && isDir.boolValue
        }
        if ws == nil { pendingDirs += dirs } else { dirs.forEach(newTab(in:)) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let e = Engine.shared { ghostty_app_set_focus(e.app, true) }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if let e = Engine.shared { ghostty_app_set_focus(e.app, false) }
    }

    private func fail(_ message: String) {
        log("can't start: \(message)")
        let alert = NSAlert()
        alert.messageText = "neoDEX couldn't start"
        alert.informativeText = message
        alert.runModal()
        NSApp.terminate(nil)
    }

    private func themeChanged(_ t: Theme) {
        Engine.shared?.reload(config: ui.engineConfig)
        main.applyTheme(t, opacity: ui.config.backgroundOpacity ?? 1)
        files.themeChanged(t)
        for c in tabs { c.setColors(accent: accent, background: paneBackground) }
    }

    private var accent: NSColor { Self.color(ui.theme.accent) }
    private var paneBackground: NSColor { Self.color(ui.theme.bg) }

    private static func color(_ hex: String) -> NSColor {
        let c = RGB(hex)
        return NSColor(srgbRed: c.r / 255, green: c.g / 255, blue: c.b / 255, alpha: 1)
    }

    // MARK: Sessions

    /// Live: attach; saved: start its shells again; unknown: a new one in the home folder.
    private func openWorkspace(_ n: String) throws -> Workspace {
        switch try daemon.list().first(where: { $0.name == n }) {
        case .some(let s) where s.live: return try daemon.get(n)
        case .some: return try daemon.resurrect(n)
        case .none: return try daemon.create(n, cwd: NSHomeDirectory())
        }
    }

    /// Show another workspace in this window. This one's shells keep running.
    private func switchWorkspace(_ n: String) -> String? {
        guard n != name else { return nil }
        let next: Workspace
        do { next = try openWorkspace(n) } catch { return "\(error)" }
        search.close(focusing: false)
        for v in panes.values { v.free() }
        panes = [:]
        tabs = []
        lastFocused = nil
        files.showTerminal()
        name = n
        ws = next
        render()
        return nil
    }

    private func wireSessions() {
        let attempt: (() throws -> Void) -> String? = { f in
            do { try f(); return nil } catch { return "\(error)" }
        }
        sessions.load = { [unowned self] in (name, try daemon.list()) }
        sessions.switchTo = { [unowned self] n in switchWorkspace(n) }
        sessions.rename = { [unowned self] from, to in
            attempt { try daemon.rename(from, to: to) } ?? { if from == name { name = to }; return nil }()
        }
        sessions.kill = { [unowned self] n in attempt { try daemon.kill(n) } }
        sessions.forget = { [unowned self] n in attempt { try daemon.forget(n) } }
        sessions.closed = { [unowned self] in focusForActiveTab(showingFile: covered) }
        ui.openSessions = { [unowned self] in showSessions(nil) }
    }

    @objc func showSessions(_ sender: Any?) {
        if sessions.list == nil { sessions.open() } else { sessions.close() }
    }

    // MARK: Showing the workspace

    private func pane(_ id: UInt32) -> PaneView {
        if let v = panes[id] { return v }
        let v = PaneView(id: id, delegate: self)
        panes[id] = v
        return v
    }

    /// Fetch the workspace again (after any change) and show it. No workspace left: quit.
    /// Any other failure keeps what's on screen: the shells are likely fine.
    private func refresh() {
        do {
            ws = try daemon.get(name)
        } catch where Daemon.isNotRunning(error) {
            ws = nil
        } catch {
            log("refresh: \(error)")
            ui.notice = "Couldn't reach neodexd: \(error)"
            NSSound.beep()
            return
        }
        render()
    }

    private func render() {
        guard let ws else {
            for (_, v) in panes { v.free() }
            panes = [:]
            NSApp.terminate(nil)
            return
        }
        while tabs.count < ws.tabs.count {
            let c = TabController()
            // Save divider drags, so the sizes come back next time.
            c.onResize = { [weak self, weak c] t in
                guard let self, let c, let i = self.tabs.firstIndex(where: { $0 === c }) else { return }
                self.change { w in if w.tabs.indices.contains(i) { w.tabs[i].root = t.root; w.tabs[i].floating = t.floating } }
            }
            tabs.append(c)
        }
        if tabs.count > ws.tabs.count { tabs.removeLast(tabs.count - ws.tabs.count) }
        for (i, tab) in ws.tabs.enumerated() {
            tabs[i].view.showFloating = showFloating
            tabs[i].show(tab, accent: accent, background: paneBackground, pane: pane)
        }
        let live = Set(ws.tabs.flatMap(\.paneIds))
        if let s = search.pane, !ws.tabs[min(max(ws.active, 0), ws.tabs.count - 1)].paneIds.contains(s.id) { search.close(focusing: false) }
        for (id, v) in panes where !live.contains(id) {
            v.free()
            panes[id] = nil
        }
        let active = min(max(ws.active, 0), tabs.count - 1)
        ui.activeTab = active
        main.terminal.content = tabs[active].view
        focusActiveTab()
        updateTitles()
        updateTypingInto()
        focusMaybeChanged()
    }

    /// Keyboard to the active tab's first pane unless one of its panes has it. Again once
    /// SwiftUI has put the terminal in the window (it can't take focus before that). Not
    /// while a file or TASKS covers the terminal: keys mustn't reach a shell you can't see.
    private func focusActiveTab() {
        guard !covered else { return }
        let tab = tabs[ui.activeTab]
        let has = (main.window.firstResponder as? NSView)?.isDescendant(of: tab.view) == true
        guard !has, let first = tab.front else { return }
        if first.window != nil {
            main.window.makeFirstResponder(first)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, first.window != nil else { return }
                self.main.window.makeFirstResponder(first)
                self.focusMaybeChanged()
            }
        }
    }

    private func updateTitles() {
        guard let ws else { return }
        ui.tabs = ws.tabs.enumerated().map { i, t in
            let focused = (main.window.firstResponder as? PaneView).flatMap { t.paneIds.contains($0.id) ? $0 : nil }
            let first = t.paneIds.first.flatMap { panes[$0] }
            let title = [t.givenName, focused?.title, first?.title, t.name].compactMap { $0 }.first { !$0.isEmpty } ?? "tab \(i + 1)"
            if i == ui.activeTab { belled.subtract(t.paneIds) }
            return TabInfo(id: i, title: title, name: t.givenName, color: t.color, bell: !belled.isDisjoint(with: t.paneIds),
                           zoomed: tabs.indices.contains(i) && tabs[i].zoomed != nil)
        }
    }

    /// Panes in other tabs whose bell rang since those tabs were last shown.
    private var belled: Set<UInt32> = []

    /// Mark the tab, and bounce the Dock icon once if you're in another app.
    func rang(_ pane: PaneView) {
        belled.insert(pane.id)
        updateTitles()
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
    }

    private weak var lastFocused: PaneView?

    /// The focused pane decides the header's folder and its tab's title. Typing in a panel's
    /// field or the palette leaves the last pane in charge.
    private func focusMaybeChanged() {
        guard let f = main.window.firstResponder as? PaneView, f !== lastFocused else { return }
        lastFocused = f
        updateTitles()
        updateCwd()
    }

    private func updateCwd() {
        guard let f = lastFocused, let cwd = daemon.paneCwd(f.id) else { return }
        let home = NSHomeDirectory()
        ui.cwd = cwd.hasPrefix(home) ? "~" + cwd.dropFirst(home.count) : cwd
        if cwd != ui.cwdPath {
            ui.cwdPath = cwd
            places.visit(cwd)
        }
    }

    private func focus(_ id: UInt32) {
        guard let v = panes[id] else { return }
        main.window.makeFirstResponder(v)
    }

    /// Change the layout, tell the daemon, show it. A pane just spawned for the change
    /// (`placing`) is ended if the change fails, so it doesn't run on unseen.
    private func change(placing new: UInt32? = nil, _ edit: (inout Workspace) -> Void) {
        guard var w = ws else { return }
        edit(&w)
        do {
            try daemon.setLayout(name, w)
        } catch {
            log("layout: \(error)")
            // Timed out: the daemon may yet place it, so leave it to the next refresh.
            if let new, (error as? DaemonError)?.description != Daemon.slow { try? daemon.killPane(new) }
            NSSound.beep()
            if "\(error)".contains("unknown field") {
                ui.notice = "Tab colours need the new neodexd: quit neoDEX and run neodexd stop (its shells end; the workspace comes back on the next launch)"
            }
        }
        refresh()
    }

    private var focusedPane: PaneView? { main.window.firstResponder as? PaneView }

    private func spawn(near pane: PaneView?) -> UInt32? {
        spawn(in: pane.flatMap { daemon.paneCwd($0.id) })
    }

    private func spawn(in cwd: String?) -> UInt32? {
        try? daemon.spawn(name, cwd: cwd)
    }

    // MARK: Actions

    /// A file or the TASKS page is shown over the terminal.
    private var covered: Bool { files.active != nil || files.tasksShown }

    private func focusForActiveTab(showingFile: Bool) {
        if showingFile {
            main.window.makeFirstResponder(files.current?.keyTarget)
        } else if let p = lastFocused ?? tabs[ui.activeTab].front {
            main.window.makeFirstResponder(p)
        }
    }

    func selectTab(_ i: Int) {
        files.showTerminal()
        guard let ws, ws.tabs.indices.contains(i), i != ui.activeTab else { return }
        change { $0.active = i }
        if tabs.indices.contains(i), let first = tabs[i].front { main.window.makeFirstResponder(first) }
    }

    func stepTab(_ by: Int) {
        let n = ui.tabs.count
        if n > 1 { selectTab((ui.activeTab + by + n) % n) }
    }

    /// Put a tab at another place in the strip; the tab you're in stays shown.
    func moveTab(_ from: Int, _ to: Int) {
        guard let ws, ws.tabs.indices.contains(from), ws.tabs.indices.contains(to), from != to else { return }
        // Its view moves along, so nothing is laid out again.
        tabs.insert(tabs.remove(at: from), at: to)
        change { w in
            let shown = w.active
            w.tabs.insert(w.tabs.remove(at: from), at: to)
            w.active = shown == from ? to : shown > from && shown <= to ? shown - 1 : shown < from && shown >= to ? shown + 1 : shown
        }
    }

    private func renameTab(_ i: Int) {
        guard ui.tabs.indices.contains(i) else { return }
        guard let name = Dialogs.ask("Rename tab", "Leave it empty to show the program's title again.",
                                     placeholder: ui.tabs[i].title, initial: ui.tabs[i].name ?? "", button: "Rename") else { return }
        change { w in if w.tabs.indices.contains(i) { w.tabs[i].name = name } }
    }

    func split(_ pane: PaneView, direction: String, before: Bool) {
        guard let ws, let t = ws.tabIndex(of: pane.id), let id = spawn(near: pane) else { return }
        change(placing: id) { w in
            // A floating pane splits the tab's first pane instead.
            let target = w.tabs[t].root.paneIds.contains(pane.id) ? pane.id : w.tabs[t].root.paneIds.first!
            _ = w.tabs[t].root.split(target, direction: direction, before: before, new: id)
        }
        focus(id)
    }

    func newTab(from pane: PaneView?) {
        newTab(id: spawn(near: pane ?? focusedPane))
    }

    func newTab(in dir: String) {
        newTab(id: spawn(in: dir))
    }

    /// A tab whose shell runs `command` (it stays a shell when the command ends).
    private func newTab(running command: String, in dir: String? = nil) {
        do {
            newTab(id: try daemon.spawn(name, cwd: dir ?? NSHomeDirectory(), run: command))
        } catch {
            ui.notice = "Couldn't open a tab: \(error)"
        }
    }

    // MARK: SSH, broadcast, forms, highlighting

    /// A tab running ssh to `host`; `remember`: list it under recent hosts (typed ones).
    private func connectSSH(_ host: String, remember: Bool = false) {
        guard let args = SSHHosts.arguments(host) else { ui.notice = "\"\(host)\" doesn't look like an SSH host"; return }
        if remember { SSHHosts.remember(host) }
        newTab(running: "ssh " + args.map(shellQuote).joined(separator: " "))
    }

    /// ⇧⌘K: pick a host from ~/.ssh/config, Tailscale or earlier ones, or type user@host[:port].
    /// Every host's port is checked at once (1 s each); hosts that answer get a green dot and
    /// move to the top when the checks are done, like `nc -z -w 1` in a shell picker.
    @objc func connectSSHAction(_ sender: Any?) {
        pickHost("SSH host, or user@host:port") { [weak self] in self?.connectSSH($0, remember: $1) }
    }

    /// The same picker, to browse a host's files in the panel under the terminal.
    @objc func browseHostAction(_ sender: Any?) {
        pickHost("Browse files on: SSH host, or user@host:port") { [weak self] host, typed in
            if typed { SSHHosts.remember(host) }
            self?.browse(host)
        }
    }

    private func browse(_ host: String) {
        ui.terminalOnly = false // the panel is hidden in it
        remote.open(host)
    }

    /// `use` gets the host, and whether it was typed by hand (now or earlier).
    private func pickHost(_ placeholder: String, _ use: @escaping (String, Bool) -> Void) {
        ui.palettePlaceholder = placeholder
        ui.paletteTyped = { q in
            SSHHosts.arguments(q) == nil ? nil : PaletteItem(label: q, hint: "connect") { use(q, true) }
        }
        ui.paletteOpenings += 1
        var hosts = SSHHosts.everything()
        var answers: [String: Bool] = [:]
        var checking = 0
        let show = { [weak self] in
            guard let self, self.ui.paletteItems != nil, self.ui.palettePlaceholder == placeholder else { return }
            var items = hosts.enumerated().map { i, h in
                PaletteItem(label: h.target, hint: h.tag.isEmpty ? h.endpoint : "\(h.endpoint)  [\(h.tag)]",
                            up: answers[h.target], dim: answers[h.target] == nil) { use(h.target, h.tag == "recent") }
            }
            if checking == 0 { items = items.filter { $0.up == true } + items.filter { $0.up != true } }
            if hosts.isEmpty {
                items = [PaletteItem(label: "No hosts in ~/.ssh/config yet. Type user@host to connect.", run: {})]
            }
            self.ui.paletteItems = items
        }
        ui.paletteItems = []
        show()
        let check: ([SSHHost]) -> Void = { list in
            checking += list.count
            for h in list {
                DispatchQueue.global(qos: .userInitiated).async {
                    let up = SSHHosts.answers(h.address, port: h.port)
                    DispatchQueue.main.async { MainActor.assumeIsolated { answers[h.target] = up; checking -= 1; show() } }
                }
            }
        }
        check(hosts)
        // Tailscale's list is the last one read; add machines that came online since.
        SSHHosts.refreshTailscale {
            let known = Set(hosts.map(\.target))
            hosts = SSHHosts.everything()
            check(hosts.filter { !known.contains($0.target) })
            show()
        }
    }

    private func editRemote(host: String?) {
        let prompt = host.map { "A file on \($0), like /etc/hosts or ~/notes.txt." } ?? "host:/path/to/file, like web:/etc/nginx/nginx.conf."
        guard let spec = Dialogs.ask("Edit a file over SSH", prompt + " It's copied here, and copied back each time you save (⌘S). The host must let you in with a key, not a password.",
                                     placeholder: host == nil ? "host:/path" : "/path", button: "Open"), !spec.isEmpty else { return }
        guard let copy = host.map({ RemoteFiles.Copy(host: $0, path: spec) }) ?? RemoteFiles.parse(spec) else {
            ui.notice = "\"\(spec)\" isn't host:/path"
            return
        }
        openRemote(copy)
    }

    /// Files on their way here to be opened.
    private var fetching: Set<String> = []

    /// Copy a file here from its host and open it in a tab.
    private func openRemote(_ copy: RemoteFiles.Copy) {
        var copy = copy
        // scp reads ~ itself only unquoted; ~/x is relative to the remote home anyway.
        if copy.path.hasPrefix("~/") { copy = RemoteFiles.Copy(host: copy.host, path: String(copy.path.dropFirst(2))) }
        if let open = files.docs.first(where: { $0.remote?.spec == copy.spec }) { files.open(open.path); return }
        guard fetching.insert(copy.spec).inserted else { return } // a double-click
        ui.notice = "Copying \(copy.spec)…"
        RemoteFiles.fetch(copy) { [weak self] result in
            guard let self else { return }
            self.fetching.remove(copy.spec)
            if self.ui.notice.hasPrefix("Copying") { self.ui.notice = "" }
            switch result {
            case .ok(let local): self.files.open(local, remote: copy)
            case .failed(let e): Dialogs.tell("Couldn't copy \(copy.spec)", e)
            }
        }
    }

    private func restoreSettings() {
        guard !files.hasUnsaved else { ui.notice = "Save or close your edited files first: neoDEX reopens after a restore"; return }
        guard BackupDialogs.restore() else { return }
        // Reopen once this one has quit.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$0\" 2>/dev/null; do sleep 0.2; done; exec open \"$1\"", String(getpid()), Bundle.main.bundlePath]
        do { try p.run() } catch { ui.notice = "Settings restored: quit and reopen neoDEX to use them"; return }
        NSApp.terminate(nil)
    }

    /// The panes that all get what's typed in any of them: one tab's. Empty: off.
    private var typingInto: Set<UInt32> = []

    /// ⌥⌘I: type into every pane of this tab at once, until it's turned off.
    @objc func toggleTypingIntoAll(_ sender: Any?) {
        let ids = tabs[ui.activeTab].panes.map(\.id)
        if typingInto.isEmpty, ids.count < 2 { ui.notice = "Split this tab first: typing in all panes needs two or more"; return }
        typingInto = typingInto.isEmpty ? Set(ids) : []
        updateTypingInto()
    }

    /// After a layout change: a new split in that tab joins, and with one pane left it's off.
    private func updateTypingInto() {
        let tab = ws?.tabs.first { !typingInto.isDisjoint(with: $0.paneIds) }
        typingInto = Set(tab?.paneIds ?? [])
        if typingInto.count < 2 { typingInto = [] }
        let shown = ws.map { $0.tabs.indices.contains(ui.activeTab) && !typingInto.isDisjoint(with: $0.tabs[ui.activeTab].paneIds) } ?? false
        ui.typingInto = shown ? peers(of: nil).count : 0
    }

    /// The panes in on it, less one. Hidden floating panes, and ones behind a zoomed pane, are left out: you can't see them.
    private func peers(of pane: PaneView?) -> [PaneView] {
        if let pane, !typingInto.contains(pane.id) { return [] }
        return typingInto.sorted().compactMap { panes[$0] }.filter { $0 !== pane && !$0.isHidden && $0.window != nil }
    }

    private var lastBroadcast = ""

    @objc func broadcastAction(_ sender: Any?) {
        var list: [(id: UInt32, label: String, checked: Bool)] = []
        for (t, tab) in tabs.enumerated() {
            let title = ui.tabs.indices.contains(t) ? ui.tabs[t].title : ""
            for (i, p) in tab.panes.enumerated() {
                // A running program would take the text as keys, so those start unticked;
                // ssh is a prompt on the other end.
                let program = (try? daemon.request("pane_info", ["pane": p.id]) as? [String: Any])?["program"] as? String
                let label = "Tab \(t + 1)" + (tab.panes.count > 1 ? ", pane \(i + 1)" : "") + (title.isEmpty ? "" : ": \(title)")
                    + (program.map { " (running \($0))" } ?? "")
                list.append((p.id, label, program == nil || program == "ssh"))
            }
        }
        guard !list.isEmpty, let b = Dialogs.broadcast(panes: list, last: lastBroadcast), !b.text.isEmpty else { return }
        lastBroadcast = b.text
        var failed: [String] = []
        for id in b.panes {
            // ⌃E ⌃U clears what's already typed at the prompt, as a palette command does.
            do { try daemon.input(id, b.run ? "\u{05}\u{15}\(b.text)\r" : b.text) } catch { failed.append("pane \(id): \(error)") }
        }
        if !failed.isEmpty { ui.notice = "Broadcast didn't reach " + failed.joined(separator: "; ") }
    }

    private func runForm(_ form: CommandForm) {
        var values: [String: String] = [:]
        while let v = Dialogs.fill(form, values: values) {
            switch form.build(v) {
            case .ok(let line):
                if let e = run(line, insert: true) { ui.notice = e }
                return
            case .failed(let label):
                values = v
                Dialogs.tell("\(label) is needed", "Fill it in, or cancel.")
            }
        }
    }

    private var highlighting: Bool { FileManager.default.fileExists(atPath: Daemon.highlightFlag) }

    private func setHighlighting(_ on: Bool) {
        if on {
            FileManager.default.createFile(atPath: Daemon.highlightFlag, contents: Data())
        } else {
            try? FileManager.default.removeItem(atPath: Daemon.highlightFlag)
        }
    }

    /// Open one of neoDEX's config files in a file tab, creating it from `starter` if missing.
    private func editConfig(_ name: String, starter: String) {
        let dir = NSHomeDirectory() + "/.config/neodex"
        let path = dir + "/" + name
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: path, contents: Data(starter.utf8))
        }
        files.open(path)
    }

    private func newTab(id: UInt32?) {
        guard let id else { return }
        change(placing: id) { w in
            w.tabs.append(Tab(name: "", root: Node(pane: id)))
            w.active = w.tabs.count - 1
        }
        focus(id)
    }

    @objc func newFloatingPane(_ sender: Any?) {
        guard let near = focusedPane, let ws, let t = ws.tabIndex(of: near.id), let id = spawn(near: near) else { return }
        showFloating = true
        change(placing: id) { w in
            var f = Floating()
            f.pane = id
            let n = Double(w.tabs[t].floating.count % 5) * 4
            f.x += n
            f.y += n
            w.tabs[t].floating.append(f)
        }
        focus(id)
    }

    @objc func toggleFloatingPanes(_ sender: Any?) {
        showFloating.toggle()
        for c in tabs {
            c.view.showFloating = showFloating
            c.view.needsLayout = true
        }
        DispatchQueue.main.async { [weak self] in self?.updateTypingInto() } // once they're hidden or shown
        if !showFloating, let f = focusedPane, tabs.contains(where: { $0.view.floating.contains { $0.pane === f } }),
           let first = tabs[ui.activeTab].front {
            main.window.makeFirstResponder(first)
        }
    }

    @objc func splitRight(_ sender: Any?) { if let p = focusedPane { split(p, direction: "right", before: false) } }
    @objc func splitDown(_ sender: Any?) { if let p = focusedPane { split(p, direction: "down", before: false) } }
    @objc func newTabAction(_ sender: Any?) { newTab(from: focusedPane) }
    @objc func closePaneAction(_ sender: Any?) {
        if let f = files.active { return files.close(f) }
        if files.tasksShown { return }
        if let p = focusedPane { confirmAndKill([p.id], what: "this pane") }
    }
    @objc func saveFile(_ sender: Any?) {
        if files.tasksShown { tasksPage.save() } else { files.current?.save() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard files.hasUnsaved else { return .terminateNow }
        DispatchQueue.main.async { [files] in
            files.confirmDiscardAll { ok in sender.reply(toApplicationShouldTerminate: ok) }
        }
        return .terminateLater
    }
    /// The search bar's next or previous match, or the open file's.
    @objc func findNextAction(_ sender: NSMenuItem) {
        if search.pane != nil, !covered {
            search.step(next: sender.tag == Int(NSFindPanelAction.next.rawValue))
        } else {
            NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: sender)
        }
    }
    @objc func toggleTerminalOnly(_ sender: Any?) { ui.terminalOnly.toggle() }
    @objc func selectTabByNumber(_ sender: NSMenuItem) { selectTab(sender.tag) }

    func closeTab(containing pane: UInt32) {
        guard let ws, let t = ws.tabIndex(of: pane) else { return }
        closeTab(at: t)
    }

    func closeTab(at t: Int) {
        guard let ws, ws.tabs.indices.contains(t) else { return }
        confirmAndKill(ws.tabs[t].paneIds, what: "this tab")
    }

    /// ⇧⌘↩: this pane fills the tab, or goes back to its place.
    func toggleZoom(_ pane: PaneView) {
        guard let ws, let i = ws.tabIndex(of: pane.id), tabs.indices.contains(i) else { return }
        let c = tabs[i]
        guard c.zoomed != nil || ws.tabs[i].paneIds.count > 1 else { return }
        c.show(ws.tabs[i], zoom: .some(c.zoomed == nil ? pane : nil), accent: accent, background: paneBackground) { panes[$0] ?? pane }
        if let s = search.pane, let z = c.zoomed, s !== z { search.close(focusing: false) } // it's out of sight
        // Not a file's or TASKS' keys, and not to a floating pane that's hidden again.
        if i == ui.activeTab, !covered { main.window.makeFirstResponder(pane.isHidden ? c.front : pane) }
        updateTitles()
        updateTypingInto()
    }

    func focusNeighbour(of pane: PaneView, next: Bool) {
        guard !covered, let c = tabs.first(where: { pane.isDescendant(of: $0.view) }) else { return }
        let all = c.panes
        guard let i = all.firstIndex(where: { $0 === pane }), all.count > 1 else { return }
        if c.zoomed != nil { toggleZoom(pane) }
        main.window.makeFirstResponder(all[(i + (next ? 1 : all.count - 1)) % all.count])
    }

    /// Run a command line at the focused pane's prompt, as if typed (^E^U first clears
    /// anything half-typed). Refused while a program runs there, since it would get the
    /// keys; `insert` only types it. nil, or why not.
    private func run(_ line: String, insert: Bool) -> String? {
        guard let pane = lastFocused ?? tabs[ui.activeTab].front else { return "No terminal pane to run it in" }
        do {
            if insert {
                try daemon.input(pane.id, line)
            } else {
                let info = try daemon.request("pane_info", ["pane": pane.id]) as? [String: Any]
                if info?["program"] is String {
                    return "A program is running in this pane; quit it first, or ⌥-click to type the command into it"
                }
                try daemon.input(pane.id, "\u{05}\u{15}\(line)\r")
            }
        } catch {
            // A daemon started by an older build doesn't know "input" yet.
            if "\(error)".contains("unknown variant") {
                return "neodexd is older than this app. Quit neoDEX and run neodexd stop; your workspace comes back on the next launch"
            }
            return "\(error)"
        }
        files.showTerminal() // so you see it run
        main.window.makeFirstResponder(pane)
        return nil
    }

    func titleChanged(_ pane: PaneView) {
        ui.commandTick += 1
        updateTitles()
        if pane === lastFocused { updateCwd() }
    }

    /// End some shells, asking first if a program other than the shell is running in one.
    private func confirmAndKill(_ ids: [UInt32], what: String) {
        let busy = ids.compactMap { id in
            (try? daemon.request("pane_info", ["pane": id]) as? [String: Any])?["program"] as? String
        }
        if !busy.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Close \(what)?"
            alert.informativeText = "\(busy.joined(separator: ", ")) is still running and will be ended. Quitting neoDEX instead keeps everything running."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        for id in ids { try? daemon.killPane(id) }
        refresh()
    }

    // MARK: Command palette

    @objc func togglePalette() {
        if ui.paletteItems == nil { openPalette() } else { closePalette() }
    }

    @objc func toggleFullScreen() { main.window.toggleFullScreen(nil) }

    private func openPalette() {
        side.commands?.load(ifNeeded: true)
        SSHHosts.refreshTailscale() // for the next time it opens
        ui.paletteOpenings += 1
        ui.paletteItems = paletteItems()
    }

    private func closePalette() {
        ui.paletteItems = nil
        ui.palettePlaceholder = nil
        ui.paletteTyped = nil
        focusForActiveTab(showingFile: covered)
    }

    private func paletteItems() -> [PaletteItem] {
        let pane = lastFocused
        let cwd = ui.cwdPath
        let report: (String?) -> Void = { [weak self] err in if let err { self?.ui.notice = err } }
        func group(_ name: String, _ items: [PaletteItem]) -> [PaletteItem] {
            items.map { var it = $0; it.group = name; return it }
        }
        var list = group("Panes and window", [
            PaletteItem(label: "New tab", hint: "⌘T") { [weak self] in self?.newTab(from: pane) },
            PaletteItem(label: "Split right", hint: "⌘D") { [weak self] in if let pane { self?.split(pane, direction: "right", before: false) } },
            PaletteItem(label: "Split down", hint: "⇧⌘D") { [weak self] in if let pane { self?.split(pane, direction: "down", before: false) } },
            PaletteItem(label: "Close pane", hint: "⌘W") { [weak self] in if let pane { self?.confirmAndKill([pane.id], what: "this pane") } },
            PaletteItem(label: "Next pane", hint: "⌘]") { [weak self] in if let pane { self?.focusNeighbour(of: pane, next: true) } },
            PaletteItem(label: "Previous pane", hint: "⌘[") { [weak self] in if let pane { self?.focusNeighbour(of: pane, next: false) } },
            PaletteItem(label: "Zoom this pane, or put it back", hint: "⇧⌘↩") { [weak self] in if let pane { self?.toggleZoom(pane) } },
            PaletteItem(label: "Find in this pane", hint: "⌘F") { pane?.perform("start_search") },
            PaletteItem(label: "New floating pane", hint: "⌥⌘F") { [weak self] in self?.newFloatingPane(nil) },
            PaletteItem(label: "Show or hide floating panes", hint: "⇧⌘F") { [weak self] in self?.toggleFloatingPanes(nil) },
            PaletteItem(label: ui.terminalOnly ? "Show panels" : "Terminal only (hide panels)", hint: "⌘B") { [weak self] in self?.ui.terminalOnly.toggle() },
            PaletteItem(label: "Toggle fullscreen", hint: "⌃⌘F") { [weak self] in self?.toggleFullScreen() },
            PaletteItem(label: "Show tasks") { [weak self] in self?.files.tasksShown = true },
            PaletteItem(label: "Sessions: switch, new, rename", hint: "⇧⌘S") { [weak self] in self?.showSessions(nil) },
        ])
        list += group("Tools", [
            PaletteItem(label: "SSH: pick a host (checks which answer)…", hint: "⇧⌘K") { [weak self] in self?.connectSSHAction(nil) },
            PaletteItem(label: "Browse files on an SSH host…", hint: "⌥⌘K") { [weak self] in self?.browseHostAction(nil) },
            PaletteItem(label: "Edit a file over SSH…") { [weak self] in self?.editRemote(host: nil) },
            PaletteItem(label: "Broadcast a command to panes…", hint: "⌥⌘B") { [weak self] in self?.broadcastAction(nil) },
            PaletteItem(label: typingInto.isEmpty ? "Type in all panes of this tab" : "Stop typing in all panes", hint: "⌥⌘I") { [weak self] in self?.toggleTypingIntoAll(nil) },
            PaletteItem(label: highlighting ? "Output highlighting: turn off" : "Output highlighting: turn on", hint: highlighting ? "on" : "off") { [weak self] in
                guard let self else { return }
                self.setHighlighting(!self.highlighting)
            },
            PaletteItem(label: "Edit output highlighting rules", hint: "highlight.toml") { [weak self] in self?.editConfig("highlight.toml", starter: highlightStarter) },
            PaletteItem(label: "Back up settings (encrypted)…") { BackupDialogs.save() },
            PaletteItem(label: "Restore settings from a backup…") { [weak self] in self?.restoreSettings() },
            PaletteItem(label: "Edit command forms", hint: "forms.toml") { [weak self] in self?.editConfig("forms.toml", starter: formsStarter) },
        ])
        list += group("SSH hosts", SSHHosts.everything().flatMap { h in [
            PaletteItem(label: "SSH: \(h.target)", hint: h.tag.isEmpty ? h.endpoint : "\(h.endpoint)  [\(h.tag)]") { [weak self] in self?.connectSSH(h.target) },
            PaletteItem(label: "Browse files on \(h.target)") { [weak self] in self?.browse(h.target) },
            PaletteItem(label: "Edit a file on \(h.target)…") { [weak self] in self?.editRemote(host: h.target) },
        ] })
        list += group("Command forms", CommandForm.all().map { f in
            PaletteItem(label: "Form: \(f.name)", hint: f.template.count > 40 ? String(f.template.prefix(39)) + "…" : f.template) { [weak self] in self?.runForm(f) }
        })
        let active = ui.activeTab
        list += group("Tabs", [
            PaletteItem(label: "Rename tab…") { [weak self] in self?.renameTab(active) },
            PaletteItem(label: "Move tab left") { [weak self] in self?.moveTab(active, active - 1) },
            PaletteItem(label: "Move tab right") { [weak self] in self?.moveTab(active, active + 1) },
        ] + (Tab.colors.map(\.name) + [nil]).map { c in
            PaletteItem(label: "Tab colour: \(c ?? "none")", hint: ui.tabs.indices.contains(active) && ui.tabs[active].color == c ? "current" : nil) { [weak self] in self?.ui.colorTab(active, c) }
        } + ui.tabs.enumerated().map { i, t in
            PaletteItem(label: "Go to tab \(i + 1): \(t.title)", hint: i < 9 ? "⌘\(i + 1)" : nil) { [weak self] in self?.selectTab(i) }
        })
        if let c = side.commands {
            let run: (String) -> Void = { [weak self] cmd in report(self?.ui.runCommand(cmd, false)) }
            var cmds = c.saved.map { cmd in PaletteItem(label: "Run: \(cmd)", hint: "saved") { run(cmd) } }
            cmds += (c.shell?.aliases ?? []).map { a in
                PaletteItem(label: "Run: \(a.name)", hint: a.value.count > 40 ? String(a.value.prefix(39)) + "…" : a.value) { run(a.name) }
            }
            cmds += (c.shell?.frequent ?? []).filter { !c.saved.contains($0.command) }.map { f in
                PaletteItem(label: "Run: \(f.command)", hint: "used \(f.count)×") { run(f.command) }
            }
            list += group("Commands", cmds)
        }
        var folders: [PaletteItem] = []
        var seen = Set<String>()
        for d in places.pinned + places.frequent(12) where seen.insert(d).inserted {
            folders.append(PaletteItem(label: "cd \(prettyPath(d))", hint: places.isPinned(d) ? "pinned" : "in this pane") { [weak self] in
                report(self?.ui.changeDir(d))
            })
            folders.append(PaletteItem(label: "New tab in \(prettyPath(d))") { [weak self] in self?.newTab(in: d) })
        }
        list += group("Folders", folders)
        if !cwd.isEmpty {
            list += group("Open in", places.appsByUse.map { app in
                PaletteItem(label: "Open \(prettyPath(cwd)) in \(app.name)") { [weak self] in report(self?.places.open(cwd, in: app)) }
            })
        }
        list += group("Themes", Theme.all.map { t in
            PaletteItem(label: "Theme: \(t.name)", hint: ui.theme.id == t.id ? "current" : nil) { [weak self] in self?.ui.setTheme(t) }
        })
        return list
    }

    // MARK: PaneDelegate

    func paneClosed(_ pane: PaneView, processAlive: Bool) {
        if processAlive {
            // Closing was asked for (⌘W): end the shell.
            confirmAndKill([pane.id], what: "this pane")
        } else {
            // The shell exited (or its daemon went away): the daemon already updated the layout.
            refresh()
        }
    }

    // MARK: Menus

    private func buildMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem()
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            item.submenu = m
            main.addItem(item)
            if title == "Window" { NSApp.windowsMenu = m }
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            return i
        }
        menu("neoDEX", [
            item("Hide neoDEX", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit neoDEX (shells keep running)", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find…", #selector(NSTextView.performFindPanelAction(_:)), "f", tag: Int(NSFindPanelAction.showFindPanel.rawValue)),
            item("Find Next", #selector(findNextAction(_:)), "g", tag: Int(NSFindPanelAction.next.rawValue)),
            item("Find Previous", #selector(findNextAction(_:)), "g", [.command, .shift], tag: Int(NSFindPanelAction.previous.rawValue)),
            item("Save File", #selector(saveFile(_:)), "s"),
        ])
        menu("Shell", [
            item("New Tab", #selector(newTabAction(_:)), "t"),
            item("Split Right", #selector(splitRight(_:)), "d"),
            item("Split Down", #selector(splitDown(_:)), "d", [.command, .shift]),
            item("New Floating Pane", #selector(newFloatingPane(_:)), "f", [.command, .option]),
            item("Show or Hide Floating Panes", #selector(toggleFloatingPanes(_:)), "f", [.command, .shift]),
            .separator(),
            item("Connect to SSH Host…", #selector(connectSSHAction(_:)), "k", [.command, .shift]),
            item("Browse Files on SSH Host…", #selector(browseHostAction(_:)), "k", [.command, .option]),
            item("Broadcast to Panes…", #selector(broadcastAction(_:)), "b", [.command, .option]),
            item("Type in All Panes of This Tab", #selector(toggleTypingIntoAll(_:)), "i", [.command, .option]),
            .separator(),
            item("Close Pane or File", #selector(closePaneAction(_:)), "w"),
        ])
        menu("View", [
            item("Command Palette…", #selector(togglePalette), "p", [.command, .shift]),
            item("Sessions…", #selector(showSessions(_:)), "s", [.command, .shift]),
            item("Terminal Only", #selector(toggleTerminalOnly(_:)), "b"),
            item("Enter Full Screen", #selector(toggleFullScreen), "f", [.command, .control]),
            .separator(),
        ]
            + (1...9).map { item("Tab \($0)", #selector(selectTabByNumber(_:)), "\($0)", tag: $0 - 1) })
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }
}

private let highlightStarter = """
# Output highlighting rules for neoDEX (turn it on in the command palette, or: neodexd highlight on).
# Your rules come before the built-in ones (IPs, URLs, UUIDs, errors, warnings, ping, git…).
# Changes apply to panes opened afterwards.
#
# builtin = false        # uncomment to use only your rules
#
# [[rule]]
# pattern = '\\bprod-[a-z0-9-]+'   # a regular expression (single quotes: no escaping)
# color = "magenta"                # black red green yellow blue magenta cyan white, or bright-red etc.
# command = "kubectl"              # only in this program's output, or ["kubectl", "k9s"]; leave out for all
"""

private let formsStarter = """
# Command forms for neoDEX's palette (Form: …). In a command, {Label} or {Label=default} is a
# field (its value is shell-quoted), and [ … ] is left out when a field inside it is empty.
#
# [[form]]
# name = "Restart a service on a host"
# command = "ssh {Host} sudo systemctl restart {Service}[ && journalctl -u {Service again} -n 20]"
"""

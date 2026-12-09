// The app: one workspace from neodexd, each of its tabs a native window tab.
// Quitting leaves every shell running; opening neoDEX again picks them up.

import AppKit
import GhosttyKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, PaneDelegate {
    /// The workspace this app shows ($NEODEX_WORKSPACE, else "main").
    let name = ProcessInfo.processInfo.environment["NEODEX_WORKSPACE"] ?? "main"
    private var daemon: Daemon!
    private var ws: Workspace?
    private var panes: [UInt32: PaneView] = [:]
    private var windows: [TabWindow] = []
    private var showFloating = true

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        guard Engine.start(delegate: self) else {
            fail("Ghostty's engine didn't start.")
            return
        }
        do {
            daemon = try Daemon()
            let known = try daemon.list().first { $0.name == name }
            switch known {
            case .some(let s) where s.live: ws = try daemon.get(name)
            case .some: ws = try daemon.resurrect(name)
            case .none: ws = try daemon.create(name, cwd: NSHomeDirectory())
            }
            render()
        } catch {
            fail("\(error)")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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

    // MARK: Showing the workspace

    private func pane(_ id: UInt32) -> PaneView {
        if let v = panes[id] { return v }
        let v = PaneView(id: id, delegate: self)
        panes[id] = v
        return v
    }

    /// Fetch the workspace again (after any change) and show it. No workspace: quit.
    private func refresh() {
        do {
            ws = try daemon.get(name)
        } catch {
            ws = nil
        }
        render()
    }

    private func render() {
        log("showing \(name): \(ws.map { "\($0.tabs.count) tabs, panes \($0.tabs.flatMap(\.paneIds))" } ?? "gone")")
        guard let ws else {
            for (_, v) in panes { v.free() }
            panes = [:]
            NSApp.terminate(nil)
            return
        }
        while windows.count < ws.tabs.count {
            let w = TabWindow(app: self)
            if let first = windows.first {
                first.window.addTabbedWindow(w.window, ordered: .above)
            }
            windows.append(w)
        }
        while windows.count > ws.tabs.count {
            let w = windows.removeLast()
            w.tabView.subviews.forEach { $0.removeFromSuperview() }
            w.window.delegate = nil
            w.window.close()
        }
        for (i, tab) in ws.tabs.enumerated() {
            windows[i].tabView.showFloating = showFloating
            windows[i].show(tab, pane: pane)
            windows[i].window.makeKeyAndOrderFront(nil)
        }
        let live = Set(ws.tabs.flatMap(\.paneIds))
        for (id, v) in panes where !live.contains(id) {
            v.free()
            panes[id] = nil
        }
        let active = min(ws.active, windows.count - 1)
        windows[active].window.makeKeyAndOrderFront(nil)
        windows[active].focusFirstIfNeeded()
    }

    private func focus(_ id: UInt32) {
        guard let v = panes[id], let w = v.window else { return }
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(v)
    }

    /// Change the layout, tell the daemon, show it.
    private func change(_ edit: (inout Workspace) -> Void) {
        guard var w = ws else { return }
        edit(&w)
        do {
            try daemon.setLayout(name, w)
        } catch {
            NSSound.beep()
        }
        refresh()
    }

    private var focusedPane: PaneView? { NSApp.keyWindow?.firstResponder as? PaneView }

    private func spawn(near pane: PaneView?) -> UInt32? {
        let cwd = pane.flatMap { daemon.paneCwd($0.id) }
        return try? daemon.spawn(name, cwd: cwd)
    }

    // MARK: Actions

    func split(_ pane: PaneView, direction: String, before: Bool) {
        guard let ws, let t = ws.tabIndex(of: pane.id), let id = spawn(near: pane) else { return }
        change { w in
            // A floating pane splits the tab's first pane instead.
            let target = w.tabs[t].root.paneIds.contains(pane.id) ? pane.id : w.tabs[t].root.paneIds.first!
            _ = w.tabs[t].root.split(target, direction: direction, before: before, new: id)
        }
        focus(id)
    }

    func newTab(from pane: PaneView?) {
        guard let id = spawn(near: pane ?? focusedPane) else { return }
        change { w in
            w.tabs.append(Tab(name: "tab \(w.tabs.count + 1)", root: Node(pane: id)))
            w.active = w.tabs.count - 1
        }
        focus(id)
    }

    @objc func newFloatingPane(_ sender: Any?) {
        guard let near = focusedPane, let ws, let t = ws.tabIndex(of: near.id), let id = spawn(near: near) else { return }
        showFloating = true
        change { w in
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
        for w in windows {
            w.tabView.showFloating = showFloating
            w.tabView.needsLayout = true
            if !showFloating, w.window.firstResponder is PaneView,
               w.tabView.floating.contains(where: { $0.0 === w.window.firstResponder }) {
                w.focusFirstIfNeeded()
            }
        }
    }

    @objc func splitRight(_ sender: Any?) { if let p = focusedPane { split(p, direction: "right", before: false) } }
    @objc func splitDown(_ sender: Any?) { if let p = focusedPane { split(p, direction: "down", before: false) } }
    @objc func newTabAction(_ sender: Any?) { newTab(from: focusedPane) }
    @objc func closePaneAction(_ sender: Any?) { if let p = focusedPane { confirmAndKill([p.id], what: "this pane") } }

    func closeTab(containing pane: UInt32) {
        guard let ws, let t = ws.tabIndex(of: pane) else { return }
        confirmAndKill(ws.tabs[t].paneIds, what: "this tab")
    }

    func focusNeighbour(of pane: PaneView, next: Bool) {
        guard let w = windows.first(where: { $0.window === pane.window }) else { return }
        let all = w.panes + w.tabView.floating.map(\.0).filter { !$0.isHidden }
        guard let i = all.firstIndex(where: { $0 === pane }), all.count > 1 else { return }
        let j = (i + (next ? 1 : all.count - 1)) % all.count
        w.window.makeFirstResponder(all[j])
        w.updateTitle()
    }

    func titleChanged(_ pane: PaneView) {
        windows.first { $0.window === pane.window }?.updateTitle()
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
        func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        menu("neoDEX", [
            item("Hide neoDEX", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit neoDEX (shells keep running)", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("Shell", [
            item("New Tab", #selector(newTabAction(_:)), "t"),
            item("Split Right", #selector(splitRight(_:)), "d"),
            item("Split Down", #selector(splitDown(_:)), "d", [.command, .shift]),
            item("New Floating Pane", #selector(newFloatingPane(_:)), "f", [.command, .option]),
            item("Show or Hide Floating Panes", #selector(toggleFloatingPanes(_:)), "f", [.command, .shift]),
            .separator(),
            item("Close Pane", #selector(closePaneAction(_:)), "w"),
        ])
        menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }
}

// A workspace tab as a native macOS window tab: its splits as NSSplitViews, its floating
// panes on top.

import AppKit

/// Lays out a tab: the split tree fills it, floating panes sit at their percent frames.
final class TabView: NSView {
    var root: NSView?
    var floating: [(PaneView, Floating)] = []
    var showFloating = true

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        root?.frame = bounds
        for (view, f) in floating {
            view.isHidden = !showFloating
            view.frame = NSRect(
                x: bounds.width * f.x / 100, y: bounds.height * f.y / 100,
                width: bounds.width * f.width / 100, height: bounds.height * f.height / 100
            ).integral
        }
    }
}

@MainActor
final class TabWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let tabView = TabView()
    weak var app: AppDelegate?
    private(set) var tab: Tab?

    init(app: AppDelegate) {
        self.app = app
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "neodex"
        window.contentView = tabView
        window.delegate = self
        window.backgroundColor = .black
        window.center()
        window.setFrameAutosaveName("neodex-tab")
    }

    func show(_ tab: Tab, pane: (UInt32) -> PaneView) {
        let changed = self.tab != tab
        self.tab = tab
        guard changed else { return }
        tabView.subviews.forEach { $0.removeFromSuperview() }
        let root = build(tab.root, pane: pane)
        tabView.addSubview(root)
        tabView.root = root
        tabView.floating = tab.floating.compactMap { f in
            guard let id = f.pane else { return nil }
            let v = pane(id)
            v.wantsLayer = true
            v.layer?.borderWidth = 1
            v.layer?.borderColor = NSColor.systemTeal.cgColor
            v.layer?.cornerRadius = 6
            v.layer?.masksToBounds = true
            tabView.addSubview(v)
            return (v, f)
        }
        tabView.needsLayout = true
        tabView.layoutSubtreeIfNeeded()
        applySizes(root, tab.root)
        updateTitle()
    }

    private func build(_ node: Node, pane: (UInt32) -> PaneView) -> NSView {
        if let id = node.pane {
            let v = pane(id)
            v.layer?.borderWidth = 0
            return v
        }
        let split = NSSplitView()
        split.isVertical = node.direction != "down"
        split.dividerStyle = .thin
        for child in node.panes {
            split.addArrangedSubview(build(child, pane: pane))
        }
        return split
    }

    /// Divider positions from the layout's percentages (unsized panes share what's left).
    private func applySizes(_ view: NSView, _ node: Node) {
        guard let split = view as? NSSplitView, node.panes.count > 1 else { return }
        let total = split.isVertical ? split.bounds.width : split.bounds.height
        let given = node.panes.compactMap(\.size).reduce(0, +)
        let unsized = node.panes.filter { $0.size == nil }.count
        let share = unsized > 0 ? max(0, 100 - given) / Double(unsized) : 0
        var at = 0.0
        for (i, child) in node.panes.dropLast().enumerated() {
            at += child.size ?? share
            split.setPosition(total * at / 100, ofDividerAt: i)
        }
        for (v, child) in zip(split.arrangedSubviews, node.panes) {
            applySizes(v, child)
        }
    }

    var panes: [PaneView] {
        func collect(_ v: NSView) -> [PaneView] {
            if let p = v as? PaneView { return [p] }
            return v.subviews.flatMap(collect)
        }
        return tabView.root.map(collect) ?? []
    }

    func focusFirstIfNeeded() {
        if !(window.firstResponder is PaneView), let first = panes.first {
            window.makeFirstResponder(first)
        }
    }

    func updateTitle() {
        let focused = (window.firstResponder as? PaneView)?.title
        let name = tab?.name ?? ""
        window.title = [focused, name].compactMap { $0?.isEmpty == false ? $0 : nil }.first ?? "neoDEX"
    }

    // The close button closes the tab, which ends its shells. (Quit keeps them running.)
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let first = tab?.paneIds.first else { return true }
        app?.closeTab(containing: first)
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        focusFirstIfNeeded()
        updateTitle()
    }
}

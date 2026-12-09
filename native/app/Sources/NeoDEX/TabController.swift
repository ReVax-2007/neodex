// One workspace tab: its splits as NSSplitViews, its floating panes on top.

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
final class TabController {
    let view = TabView()
    private(set) var tab: Tab?

    func show(_ tab: Tab, accent: NSColor, pane: (UInt32) -> PaneView) {
        guard self.tab != tab else { return }
        self.tab = tab
        view.subviews.forEach { $0.removeFromSuperview() }
        let root = build(tab.root, pane: pane)
        view.addSubview(root)
        view.root = root
        view.floating = tab.floating.compactMap { f in
            guard let id = f.pane else { return nil }
            let v = pane(id)
            v.wantsLayer = true
            v.layer?.borderWidth = 1
            v.layer?.borderColor = accent.cgColor
            v.layer?.cornerRadius = 4
            v.layer?.masksToBounds = true
            view.addSubview(v)
            return (v, f)
        }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        applySizes(root, tab.root)
    }

    func setAccent(_ c: NSColor) {
        for (v, _) in view.floating { v.layer?.borderColor = c.cgColor }
    }

    private func build(_ node: Node, pane: (UInt32) -> PaneView) -> NSView {
        if let id = node.pane {
            let v = pane(id)
            v.layer?.borderWidth = 0
            v.layer?.cornerRadius = 0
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

    /// Tiled panes in order, then visible floating ones.
    var panes: [PaneView] {
        func collect(_ v: NSView) -> [PaneView] {
            if let p = v as? PaneView { return [p] }
            return v.subviews.flatMap(collect)
        }
        return (view.root.map(collect) ?? []) + view.floating.map(\.0).filter { !$0.isHidden }
    }
}

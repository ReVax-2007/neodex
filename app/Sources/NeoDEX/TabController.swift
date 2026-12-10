// One workspace tab: its splits as NSSplitViews, its floating panes on top.

import AppKit

/// Lays out a tab: the split tree fills it, floating panes sit at their percent frames.
final class TabView: NSView {
    var root: NSView?
    var floating: [(PaneView, Floating)] = []
    var showFloating = true
    /// Split sizes to set once the tab has its real size (it has none until it's in the window).
    var pendingSizes: ((NSView) -> Void)?

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        root?.frame = bounds
        if let apply = pendingSizes, let root, bounds.width > 0, bounds.height > 0 {
            pendingSizes = nil
            root.layoutSubtreeIfNeeded()
            apply(root)
        }
        for (view, f) in floating {
            view.isHidden = !showFloating
            view.frame = NSRect(
                x: bounds.width * f.x / 100, y: bounds.height * f.y / 100,
                width: bounds.width * f.width / 100, height: bounds.height * f.height / 100
            ).integral
        }
    }
}

/// A split whose divider drags are reported when they end (the drag runs inside mouseDown,
/// which the split view only gets on a divider).
private final class DividerSplitView: NSSplitView {
    var dragged: (() -> Void)?

    override func mouseDown(with e: NSEvent) {
        super.mouseDown(with: e)
        dragged?()
    }
}

@MainActor
final class TabController {
    let view = TabView()
    private(set) var tab: Tab?
    /// A divider was dragged: the tab with its splits' new percentages, to save.
    var onResize: ((Tab) -> Void)?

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
        let node = tab.root
        view.pendingSizes = { [weak self] v in self?.applySizes(v, node) }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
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
        let split = DividerSplitView()
        split.dragged = { [weak self] in self?.dividerMoved() }
        split.isVertical = node.direction != "down"
        split.dividerStyle = .thin
        for child in node.panes {
            split.addArrangedSubview(build(child, pane: pane))
        }
        return split
    }

    private func dividerMoved() {
        guard var t = tab, let root = view.root else { return }
        let measured = Self.measure(root, t.root)
        guard measured != t.root else { return }
        t.root = measured
        tab = t // already on screen, so the re-render that follows the save changes nothing
        onResize?(t)
    }

    /// The node with each split's children sized as on screen, in percent (0.1 steps).
    private static func measure(_ view: NSView, _ node: Node) -> Node {
        guard let split = view as? NSSplitView, split.arrangedSubviews.count == node.panes.count, node.panes.count > 1 else {
            return node
        }
        var node = node
        let lengths = split.arrangedSubviews.map { split.isVertical ? $0.frame.width : $0.frame.height }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return node }
        for (i, v) in split.arrangedSubviews.enumerated() {
            node.panes[i] = measure(v, node.panes[i])
            node.panes[i].size = (Double(lengths[i] / total) * 1000).rounded() / 10
        }
        return node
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

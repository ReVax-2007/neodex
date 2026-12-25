// One workspace tab: its splits as NSSplitViews, its floating panes on top.

import AppKit

/// Lays out a tab: the split tree fills it, floating panes sit at their percent frames.
final class TabView: NSView {
    var root: NSView?
    var floating: [FloatingFrame] = []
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
        for view in floating {
            let f = view.place
            view.isHidden = !showFloating
            view.pane.isHidden = !showFloating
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
    /// A divider or a floating pane was dragged: the tab with its new places, to save.
    var onResize: ((Tab) -> Void)?
    /// The pane filling the tab, with the others out of sight. Ends when a pane comes or goes.
    private(set) var zoomed: PaneView?
    /// The panes in the splits, in order.
    private var tiled: [PaneView] = []

    func show(_ tab: Tab, zoom: PaneView?? = nil, accent: NSColor, background: NSColor, pane: (UInt32) -> PaneView) {
        guard self.tab != tab || zoom != nil else { return }
        if let zoom { zoomed = zoom } else if self.tab?.paneIds != tab.paneIds { zoomed = nil }
        self.tab = tab
        view.subviews.forEach { $0.removeFromSuperview() }
        tiled = tab.root.paneIds.map(pane)
        for p in tiled { p.isHidden = false }
        if let z = zoomed {
            z.isHidden = false
            z.layer?.borderWidth = 0
            z.layer?.cornerRadius = 0
            view.addSubview(z)
            view.root = z
            view.floating = []
            view.needsLayout = true
            view.layoutSubtreeIfNeeded()
            return
        }
        let root = build(tab.root, pane: pane)
        view.addSubview(root)
        view.root = root
        view.floating = tab.floating.compactMap { f in
            guard let id = f.pane else { return nil }
            let v = FloatingFrame(pane(id), f)
            v.colors(accent: accent, background: background)
            v.moved = { [weak self, weak v] _, done in
                guard let self, let v else { return }
                self.view.needsLayout = true
                self.view.window?.invalidateCursorRects(for: v)
                if done { self.floatingMoved(id, v.place) }
            }
            view.addSubview(v)
            return v
        }
        let node = tab.root
        view.pendingSizes = { [weak self] v in self?.applySizes(v, node) }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    func setColors(accent: NSColor, background: NSColor) {
        for v in view.floating { v.colors(accent: accent, background: background) }
    }

    private func floatingMoved(_ id: UInt32, _ place: Floating) {
        guard var t = tab, let i = t.floating.firstIndex(where: { $0.pane == id }) else { return }
        t.floating[i] = place
        tab = t // already on screen
        onResize?(t)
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

    /// Tiled panes in order (behind a zoomed one too), then visible floating ones.
    var panes: [PaneView] {
        let floating = zoomed.map { tiled.contains($0) ? [] : [$0] } ?? view.floating.map(\.pane).filter { !$0.isHidden }
        return tiled + floating
    }
    /// The one to focus when the tab is shown.
    var front: PaneView? { zoomed ?? tiled.first }
}

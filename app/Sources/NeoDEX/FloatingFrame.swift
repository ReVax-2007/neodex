// The frame around a floating pane: a bar along the top to move it by, and edges to resize it.

import AppKit

final class FloatingFrame: NSView {
    private static let bar: CGFloat = 14
    /// How far in from an edge a drag resizes. The pane starts after it.
    private static let edge: CGFloat = 4
    /// Smallest size, as neodexd has it: percent of the tab.
    static let smallest = 5.0

    let pane: PaneView
    /// The place in percent of the tab: while dragging, and `true` when let go.
    var moved: ((Floating, Bool) -> Void)?
    private(set) var place: Floating
    private var grab: (edges: Edges, from: NSPoint, place: Floating)?

    private struct Edges: OptionSet {
        let rawValue: Int
        static let left = Edges(rawValue: 1), right = Edges(rawValue: 2), top = Edges(rawValue: 4), bottom = Edges(rawValue: 8)
    }

    override var isFlipped: Bool { true }

    init(_ pane: PaneView, _ place: Floating) {
        self.pane = pane
        self.place = place
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        pane.layer?.borderWidth = 0
        pane.layer?.cornerRadius = 0
        addSubview(pane)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func colors(accent: NSColor, background: NSColor) {
        layer?.borderColor = accent.cgColor
        layer?.backgroundColor = background.cgColor
    }

    override func layout() {
        super.layout()
        let e = Self.edge
        pane.frame = NSRect(x: e, y: Self.bar, width: max(1, bounds.width - 2 * e), height: max(1, bounds.height - Self.bar - e))
    }

    private func edges(at p: NSPoint) -> Edges {
        // Corners reach a bit further along, so they're easy to hit.
        let e = Self.edge, corner: CGFloat = 12
        var on: Edges = []
        if p.x < e { on.insert(.left) } else if p.x >= bounds.width - e { on.insert(.right) }
        if p.y < e { on.insert(.top) } else if p.y >= bounds.height - e { on.insert(.bottom) }
        guard !on.isEmpty else { return on }
        if p.x < corner { on.insert(.left) } else if p.x >= bounds.width - corner { on.insert(.right) }
        if p.y < corner { on.insert(.top) } else if p.y >= bounds.height - corner { on.insert(.bottom) }
        return on
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        guard let tab = superview else { return }
        window?.makeFirstResponder(pane)
        grab = (edges(at: convert(e.locationInWindow, from: nil)), tab.convert(e.locationInWindow, from: nil), place)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let tab = superview, let g = grab, tab.bounds.width > 0, tab.bounds.height > 0 else { return }
        let at = tab.convert(e.locationInWindow, from: nil)
        place = Self.drag(g.place, g.edges.rawValue, Double((at.x - g.from.x) / tab.bounds.width * 100), Double((at.y - g.from.y) / tab.bounds.height * 100))
        moved?(place, false)
    }

    override func mouseUp(with e: NSEvent) {
        guard let g = grab else { return }
        grab = nil
        if g.place != place { moved?(place, true) }
    }

    /// `f` moved (no edges) or resized by dx, dy percent, kept inside the tab; 0.1 steps.
    private static func drag(_ f: Floating, _ raw: Int, _ dx: Double, _ dy: Double) -> Floating {
        let on = Edges(rawValue: raw)
        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { (min(max(v, lo), max(lo, hi)) * 10).rounded() / 10 }
        var r = f
        if on.isEmpty {
            r.x = clamp(f.x + dx, 0, 100 - f.width)
            r.y = clamp(f.y + dy, 0, 100 - f.height)
        }
        // An edge moves; the one across from it stays.
        if on.contains(.left) { r.x = clamp(f.x + dx, 0, f.x + f.width - smallest); r.width = f.x + f.width - r.x }
        if on.contains(.right) { r.width = clamp(f.width + dx, smallest, 100 - f.x) }
        if on.contains(.top) { r.y = clamp(f.y + dy, 0, f.y + f.height - smallest); r.height = f.y + f.height - r.y }
        if on.contains(.bottom) { r.height = clamp(f.height + dy, smallest, 100 - f.y) }
        // Rounding mustn't make it too small or push it over the side: neodexd refuses those.
        r.width = max(r.width, smallest)
        r.height = max(r.height, smallest)
        r.x = min(r.x, 100 - r.width)
        r.y = min(r.y, 100 - r.height)
        return r
    }

    override func resetCursorRects() {
        let e = Self.edge, w = bounds.width, h = bounds.height
        addCursorRect(NSRect(x: 0, y: e, width: e, height: h - 2 * e), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: w - e, y: e, width: e, height: h - 2 * e), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: 0, y: 0, width: w, height: e), cursor: .resizeUpDown)
        addCursorRect(NSRect(x: 0, y: h - e, width: w, height: e), cursor: .resizeUpDown)
        addCursorRect(NSRect(x: e, y: e, width: w - 2 * e, height: Self.bar - e), cursor: .openHand)
    }
}

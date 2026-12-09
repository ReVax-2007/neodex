// One pane: a libghostty surface (Metal-rendered terminal) whose program is
// `neodexd attach-pane ID`, so the shell itself lives in the daemon.

import AppKit
import GhosttyKit

@MainActor protocol PaneDelegate: AnyObject {
    func paneClosed(_ pane: PaneView, processAlive: Bool)
}

final class PaneView: NSView {
    let id: UInt32
    private(set) var surface: ghostty_surface_t?
    weak var delegate: PaneDelegate?
    var title = ""
    private var tracking: NSTrackingArea?

    private static var bySurface: [ghostty_surface_t: Unmanaged<PaneView>] = [:]

    static func of(_ surface: ghostty_surface_t?) -> PaneView? {
        surface.flatMap { bySurface[$0]?.takeUnretainedValue() }
    }

    static func from(_ userdata: UnsafeMutableRawPointer?) -> PaneView? {
        userdata.map { Unmanaged<PaneView>.fromOpaque($0).takeUnretainedValue() }
    }

    init(id: UInt32, delegate: PaneDelegate) {
        self.id = id
        self.delegate = delegate
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true

        var cfg = ghostty_surface_config_new()
        let me = Unmanaged.passUnretained(self).toOpaque()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        cfg.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: me))
        cfg.userdata = me
        cfg.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        cfg.context = GHOSTTY_SURFACE_CONTEXT_SPLIT
        let command = "\(Self.quote(Daemon.binary)) attach-pane \(id)"
        surface = command.withCString { cmd in
            cfg.command = cmd
            return ghostty_surface_new(Engine.shared.app, &cfg)
        }
        registerForDraggedTypes([.fileURL])
        if let surface {
            Self.bySurface[surface] = Unmanaged.passUnretained(self)
        } else {
            log("pane \(id): the engine couldn't make a terminal surface")
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// End the surface (its attach process exits; the shell stays in the daemon unless
    /// the daemon was told to kill it).
    func free() {
        guard let s = surface else { return }
        Self.bySurface[s] = nil
        surface = nil
        ghostty_surface_free(s)
        removeFromSuperview()
    }

    private static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Dropped files

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    /// Type the paths at the cursor, quoted where the shell needs it (like Terminal.app).
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let surface,
              let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        let text = urls.map { Self.shellArg($0.path) }.joined(separator: " ") + " "
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
        window?.makeFirstResponder(self)
        return true
    }

    private static func shellArg(_ s: String) -> String {
        s.range(of: #"^[\w@%+=:,./-]+$"#, options: .regularExpression) != nil ? s : quote(s)
    }

    // MARK: Size and focus

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, true) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        if let surface { ghostty_surface_set_focus(surface, false) }
        return true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewDidChangeBackingProperties()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let surface, let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        let scale = convertToBacking(NSRect(x: 0, y: 0, width: 1, height: 1)).width
        ghostty_surface_set_content_scale(surface, scale, scale)
        if let n = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 {
            ghostty_surface_set_display_id(surface, n)
        }
        updateSize()
    }

    private func updateSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let px = convertToBacking(bounds).size
        ghostty_surface_set_size(surface, UInt32(px.width), UInt32(px.height))
    }

    // MARK: Keyboard

    private func keyEvent(_ e: NSEvent, _ action: ghostty_input_action_e) -> ghostty_input_key_s {
        var k = ghostty_input_key_s()
        k.action = action
        k.keycode = UInt32(e.keyCode)
        k.mods = Self.mods(e.modifierFlags)
        // Control and command never make text; the rest may have.
        k.consumed_mods = Self.mods(e.modifierFlags.subtracting([.control, .command]))
        k.unshifted_codepoint = e.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        k.composing = false
        k.text = nil
        return k
    }

    /// The text a key makes, leaving control characters and function keys to the engine.
    private static func text(_ e: NSEvent) -> String? {
        guard let chars = e.characters, !chars.isEmpty else { return nil }
        if chars.unicodeScalars.count == 1, let s = chars.unicodeScalars.first {
            if s.value < 0x20 { return e.characters(byApplyingModifiers: e.modifierFlags.subtracting(.control)) }
            if (0xF700...0xF8FF).contains(s.value) { return nil }
        }
        return chars
    }

    @discardableResult
    private func send(_ e: NSEvent, _ action: ghostty_input_action_e) -> Bool {
        guard let surface else { return false }
        var k = keyEvent(e, action)
        if action != GHOSTTY_ACTION_RELEASE, let text = Self.text(e) {
            return text.withCString { p in
                k.text = p
                return ghostty_surface_key(surface, k)
            }
        }
        return ghostty_surface_key(surface, k)
    }

    override func keyDown(with e: NSEvent) {
        send(e, e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS)
    }

    override func keyUp(with e: NSEvent) {
        send(e, GHOSTTY_ACTION_RELEASE)
    }

    /// ⌘ shortcuts reach the focused pane's keybindings (split, new tab, copy, paste,
    /// close...) before the menus.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self, let surface else { return false }
        var flags = ghostty_binding_flags_e(0)
        let k = keyEvent(e, GHOSTTY_ACTION_PRESS)
        let bound = (Self.text(e) ?? "").withCString { p -> Bool in
            var k = k
            k.text = p
            return ghostty_surface_key_is_binding(surface, k, &flags)
        }
        guard bound else { return false }
        send(e, GHOSTTY_ACTION_PRESS)
        return true
    }

    static func mods(_ f: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var m = GHOSTTY_MODS_NONE.rawValue
        if f.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if f.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if f.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if f.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        if f.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(m)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
        super.updateTrackingAreas()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func position(_ e: NSEvent) {
        guard let surface else { return }
        let p = convert(e.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, p.x, bounds.height - p.y, Self.mods(e.modifierFlags))
    }

    private func button(_ e: NSEvent, _ state: ghostty_input_mouse_state_e, _ b: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        position(e)
        _ = ghostty_surface_mouse_button(surface, state, b, Self.mods(e.modifierFlags))
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }
    override func mouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT) }
    override func rightMouseDown(with e: NSEvent) { button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) }
    override func rightMouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) }
    override func otherMouseDown(with e: NSEvent) { button(e, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE) }
    override func otherMouseUp(with e: NSEvent) { button(e, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE) }
    override func mouseMoved(with e: NSEvent) { position(e) }
    override func mouseDragged(with e: NSEvent) { position(e) }
    override func rightMouseDragged(with e: NSEvent) { position(e) }
    override func otherMouseDragged(with e: NSEvent) { position(e) }

    override func scrollWheel(with e: NSEvent) {
        guard let surface else { return }
        var x = e.scrollingDeltaX, y = e.scrollingDeltaY
        var mods: Int32 = 0
        if e.hasPreciseScrollingDeltas {
            x *= 2
            y *= 2
            mods |= 1
        }
        ghostty_surface_mouse_scroll(surface, x, y, mods)
    }
}

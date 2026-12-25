// Typing into a pane through macOS's text input: dead keys (^ then e gives ê), input
// methods, the emoji picker, dictation and the press-and-hold accents. After Ghostty's own
// SurfaceView_AppKit.swift (MIT, see Ghostty-LICENSE).

import AppKit
import Carbon
import GhosttyKit

extension PaneView {
    /// The current keyboard layout or input method.
    private static var inputSource: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    override func keyDown(with e: NSEvent) {
        guard let surface else { return }
        // Option may be Alt instead of typing symbols (macos-option-as-alt in engine.conf).
        // Hidden bits in the flags matter to dead keys, so change only these four. And the
        // same event object must be passed on when nothing changes, or Korean input breaks.
        let wanted = ghostty_surface_key_translation_mods(surface, Self.mods(e.modifierFlags)).rawValue
        var flags = e.modifierFlags
        for (flag, bit) in [(NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL),
                            (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER)] {
            if wanted & bit.rawValue != 0 { flags.insert(flag) } else { flags.remove(flag) }
        }
        let typed = flags == e.modifierFlags ? e : NSEvent.keyEvent(
            with: e.type, location: e.locationInWindow, modifierFlags: flags, timestamp: e.timestamp,
            windowNumber: e.windowNumber, context: nil,
            characters: e.characters(byApplyingModifiers: flags) ?? "",
            charactersIgnoringModifiers: e.charactersIgnoringModifiers ?? "",
            isARepeat: e.isARepeat, keyCode: e.keyCode) ?? e
        let action = e.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        let wasComposing = hasMarkedText()
        let sourceBefore = wasComposing ? nil : Self.inputSource
        committed = []
        // It's being typed now: doCommand mustn't send it round again, or ⌃ keys arrive twice.
        lastKeyEquivalent = nil
        interpretKeyEvents([typed])
        let texts = committed ?? []
        committed = nil
        // The key switched the keyboard layout: it wasn't for the terminal.
        if !wasComposing && sourceBefore != Self.inputSource { return }
        syncPreedit(clear: wasComposing)

        let composing = wasComposing || hasMarkedText()
        // While composing, a bare control character (backspace, ⌃H) belongs to the input method.
        func swallowed(_ s: String?) -> Bool {
            guard composing, let s, s.unicodeScalars.count == 1 else { return false }
            return s.unicodeScalars.first!.value < 0x20
        }
        if texts.isEmpty {
            if !swallowed(e.characters) { send(e, action, text: Self.text(typed), flags: flags, composing: composing) }
        } else if wasComposing {
            for t in texts where !swallowed(t) { type(t) }
            // An arrow that ended the composition still moves the cursor. (Left doesn't:
            // the input method already left the cursor where it should be.)
            let plainLeft = Int(e.keyCode) == kVK_LeftArrow && flags.isDisjoint(with: [.shift, .control, .option, .command])
            if [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(Int(e.keyCode)), !plainLeft {
                send(e, action, flags: flags)
            }
        } else {
            for t in texts { send(e, action, text: t, flags: flags) }
        }
    }

    override func keyUp(with e: NSEvent) {
        send(e, GHOSTTY_ACTION_RELEASE)
    }

    /// ⌘ held over a link underlines it, so the engine needs to hear about modifiers alone.
    override func flagsChanged(with e: NSEvent) {
        guard !hasMarkedText() else { return }
        let held: NSEvent.ModifierFlags
        switch Int(e.keyCode) {
        case kVK_CapsLock: held = .capsLock
        case kVK_Shift, kVK_RightShift: held = .shift
        case kVK_Control, kVK_RightControl: held = .control
        case kVK_Option, kVK_RightOption: held = .option
        case kVK_Command, kVK_RightCommand: held = .command
        default: return
        }
        send(e, e.modifierFlags.contains(held) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE)
    }

    /// Typed text that didn't come from one key: a finished composition, an emoji, dictation.
    /// Sent as a key press, so programs don't take it for a paste.
    private func type(_ text: String) {
        typeHere(text)
        for p in Self.peers(self) { p.typeHere(text) }
    }

    private func typeHere(_ text: String) {
        guard let surface, !text.isEmpty else { return }
        var k = ghostty_input_key_s()
        k.action = GHOSTTY_ACTION_PRESS
        text.withCString { p in
            k.text = p
            _ = ghostty_surface_key(surface, k)
        }
    }

    /// Show (or clear) the text being composed at the cursor.
    private func syncPreedit(clear: Bool = true) {
        guard let surface else { return }
        if hasMarkedText() {
            marked.withCString { ghostty_surface_preedit(surface, $0, UInt(marked.utf8.count)) }
        } else if clear {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    private static func string(_ any: Any) -> String {
        (any as? NSAttributedString)?.string ?? any as? String ?? ""
    }
}

extension PaneView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        unmarkText()
        let s = Self.string(string)
        if committed != nil { committed!.append(s) } else { type(s) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = Self.string(string)
        if committed == nil { syncPreedit() } // outside a key press, e.g. a layout switch
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        marked = ""
        syncPreedit()
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }
    func markedRange() -> NSRange { hasMarkedText() ? NSRange(location: 0, length: marked.utf16.count) : NSRange(location: NSNotFound, length: 0) }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the input method puts its candidates: at the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let r = NSRect(x: x, y: bounds.height - y, width: range.length == 0 ? 0 : w, height: h)
        return window.convertToScreen(convert(r, to: nil))
    }

    /// Keys AppKit has a command for (arrows, Return, Delete…): keyDown sends them, so there's
    /// nothing to do here, and nothing to beep about. A ⌘ or ⌃ key that reached this through
    /// performKeyEquivalent goes round again, to be typed.
    override func doCommand(by selector: Selector) {
        if let t = lastKeyEquivalent, let e = NSApp.currentEvent, e.timestamp == t { NSApp.sendEvent(e) }
    }
}
